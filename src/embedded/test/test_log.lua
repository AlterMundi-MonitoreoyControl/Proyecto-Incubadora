-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

package.path = package.path .. ";../app/?.lua" .. ";../libs/?.lua"

local uptime = 0
_G.node = { uptime = function() return uptime end, heap = function() return 100000 end }
_G.wifi = { sta = { getmac = function() return "44:1d:64:39:4a:e8" end } }
_G.time = {
    get = function() return 1000 end,
    getlocal = function() return { year = 2026, mon = 1, day = 1, hour = 0, min = 0, sec = 0, dst = 0 } end,
}
-- http.createConnection simulado como en el firmware: request() falla con "cannot create rtos
-- task" mientras sin_memoria > 0, y si no, guarda el cuerpo y el callback "complete"
local red = {}
local function http_simulado()
    red.enviados, red.respuestas, red.sin_memoria, red.opciones = {}, {}, 0, nil
    _G.http = { POST = 2, createConnection = function(url, metodo, opciones)
        red.opciones = opciones
        local c, cb = {}, {}
        function c:setbody(b) self.cuerpo = b end
        function c:on(ev, fn) cb[ev] = fn end
        function c:request()
            if red.sin_memoria > 0 then
                red.sin_memoria = red.sin_memoria - 1
                error("cannot create rtos task")
            end
            table.insert(red.enviados, self.cuerpo)
            table.insert(red.respuestas, cb.complete)
        end
        return c
    end }
end
http_simulado()

local log = require("log")
log.grafana = false
log.ntfy_enabled = false

describe("log: suscriptores de errores e hitos", function()
    before_each(function()
        log.error_listeners = {}
        log.milestone_listeners = {}
        log.milestones = {}
    end)

    it("avisa cada error, aunque esté limitado por el throttle", function()
        local recibidos = {}
        log.on_error(function(tipo, mensaje) table.insert(recibidos, tipo .. ":" .. mensaje) end)
        log.addError("rotation", "a")
        log.addError("rotation", "b")
        log.addError("rotation", "c")
        assert.are.same({ "rotation:a", "rotation:b", "rotation:c" }, recibidos)
    end)

    it("un suscriptor que falla no corta a los demás ni al que reporta", function()
        local llamado = false
        log.on_error(function() error("roto") end)
        log.on_error(function() llamado = true end)
        log.addError("sensors", "x")
        assert.is_true(llamado)
        assert.are.equal("x", log.errors.sensors[#log.errors.sensors]:match("^[^,]*"))
    end)

    it("un hito se avisa una sola vez y guarda cuándo se alcanzó", function()
        local avisos = {}
        log.on_milestone(function(nombre) table.insert(avisos, nombre) end)
        uptime = 5000000
        log.milestone("api_ok")
        uptime = 9000000
        log.milestone("api_ok")
        log.milestone("rotacion_ok")
        assert.are.same({ "api_ok", "rotacion_ok" }, avisos)
        assert.are.equal(5000000, log.milestones.api_ok)
    end)
end)

describe("log.http_post: no deja a la placa sin memoria", function()
    local heap
    before_each(function()
        heap = 100000
        uptime = 1000000
        log.http_en_curso, log.alertas_pendientes = {}, {}
        package.loaded.ota = nil
        _G.node.heap = function() return heap end
        http_simulado()
    end)

    it("manda de a uno: ningún destino manda hasta que llega la respuesta", function()
        assert.is_true(log.http_post("mediciones", "u", {}, "a"))
        assert.are.equal(log.http_timeout, red.opciones.timeout)
        assert.is_true(red.opciones.async)
        assert.is_false(log.http_post("mediciones", "u", {}, "b"))
        assert.is_false(log.http_post("ntfy", "u", {}, "c")) -- tampoco otro destino
        red.respuestas[1](204)
        assert.is_true(log.http_post("ntfy", "u", {}, "d"))
        assert.are.same({ "a", "d" }, red.enviados)
    end)

    it("si la respuesta nunca llega, vuelve a mandar después de 2 timeouts", function()
        log.http_post("mediciones", "u", {}, "a")
        uptime = uptime + log.http_timeout * 2000 - 1
        assert.is_false(log.http_post("mediciones", "u", {}, "b"))
        uptime = uptime + 1
        assert.is_true(log.http_post("mediciones", "u", {}, "c"))
    end)

    it("si uptime volvió a empezar, no queda bloqueado", function()
        log.http_post("mediciones", "u", {}, "a")
        uptime = 10
        assert.is_true(log.http_post("mediciones", "u", {}, "b"))
    end)

    it("con poca memoria no manda", function()
        heap = 15000
        assert.is_false(log.http_post("mediciones", "u", {}, "a"))
        assert.are.equal(0, #red.enviados)
    end)

    it("mientras la OTA trabaja no manda", function()
        package.loaded.ota = { ocupado = true }
        assert.is_false(log.http_post("mediciones", "u", {}, "a"))
        package.loaded.ota.ocupado = false
        assert.is_true(log.http_post("mediciones", "u", {}, "a"))
    end)

    it("si no puede crear la tarea (cannot create rtos task) lo dice en el momento y no queda en curso", function()
        red.sin_memoria = 1
        local ok, motivo = log.http_post("mediciones", "u", {}, "a")
        assert.is_false(ok)
        assert.are.equal("error", motivo)
        assert.is_nil(log.http_en_curso.mediciones)
        assert.is_true(log.http_post("mediciones", "u", {}, "b"))
    end)
end)

describe("log.al_error: falta de memoria en http.post", function()
    local reinicios, alarmas
    before_each(function()
        reinicios, alarmas = 0, {}
        _G.node.restart = function() reinicios = reinicios + 1 end
        _G.tmr = { ALARM_SINGLE = 0, create = function()
            return { alarm = function(_, ms, _, fn) table.insert(alarmas, ms); fn() end }
        end }
    end)

    it("no reinicia si http.post no pudo crear su tarea", function()
        log.al_error("cannot create rtos task\\nstack traceback:\\n\\t[C]: ?")
        assert.are.equal(0, reinicios)
    end)

    it("cualquier otro error reinicia a los 2 s, como NodeMCU", function()
        log.al_error("A/main.lua:3: attempt to call nil")
        assert.are.same({ 2000 }, alarmas)
        assert.are.equal(1, reinicios)
    end)
end)

describe("log: las alertas tienen prioridad sobre Grafana y se reintentan", function()
    local heap, alarmas
    before_each(function()
        heap, alarmas = 30000, {}
        uptime = 1000000
        log.http_en_curso, log.alertas_pendientes, log.alertas_sin_memoria = {}, {}, false
        log.ntfy_enabled, log.ntfy_url = true, "http://ntfy/x"
        log._last_ntfy = nil
        package.loaded.ota = nil
        _G.node.heap = function() return heap end
        _G.time.get = function() return 1000 + uptime / 1000000 end
        http_simulado()
        _G.tmr = { ALARM_SINGLE = 0, create = function()
            return { alarm = function(_, ms, _, fn) table.insert(alarmas, fn) end }
        end }
    end)
    local function disparar()
        local fns = alarmas
        alarmas = {}
        for _, fn in ipairs(fns) do fn() end
    end

    it("Grafana necesita más memoria que las alertas", function()
        heap = 22000
        assert.is_false(log.http_post("mediciones", "u", {}, "m"))
        assert.is_true(log.http_post("ntfy", "u", {}, "a"))
    end)

    it("una alerta sin memoria queda pendiente y Grafana espera hasta que salga", function()
        heap = 15000
        log.send_to_ntfy("temperatura alta")
        assert.are.equal(1, #log.alertas_pendientes)
        heap = 30000
        local ok, motivo = log.http_post("mediciones", "u", {}, "m")
        assert.is_false(ok)
        assert.are.equal("alertas pendientes", motivo)
        disparar() -- reintento a los 30 s
        assert.are.same({ "temperatura alta" }, red.enviados)
        assert.are.equal(0, #log.alertas_pendientes)
        red.respuestas[1](200)
        assert.is_true(log.http_post("mediciones", "u", {}, "m"))
    end)

    it("si ntfy rechaza (429), la alerta queda en cola pero Grafana sigue mandando", function()
        log.send_to_ntfy("a")
        red.respuestas[1](429)
        assert.are.equal(1, #log.alertas_pendientes)
        assert.is_true(log.http_post("mediciones", "u", {}, "m"))
        red.respuestas[2](204)
        disparar() -- el reintento programado sale y se vacía la cola
        red.respuestas[3](200)
        assert.are.equal(0, #log.alertas_pendientes)
    end)

    it("si el servidor no responde 200 la alerta vuelve a la cola, hasta 5 intentos", function()
        log.send_to_ntfy("a")
        for _ = 1, 4 do
            red.respuestas[#red.respuestas](500)
            assert.are.equal(1, #log.alertas_pendientes)
            disparar()
        end
        red.respuestas[#red.respuestas](500) -- quinto fallo: se descarta
        assert.are.equal(0, #log.alertas_pendientes)
        assert.are.equal(5, #red.enviados)
    end)

    it("guarda solo las últimas 3 y las manda en orden, de a una", function()
        heap = 15000
        for _, t in ipairs({ "1", "2", "3", "4" }) do log.send_to_ntfy(t) end
        assert.are.equal(3, #log.alertas_pendientes)
        heap = 30000
        for _ = 1, 3 do
            disparar()
            red.respuestas[#red.respuestas](200)
        end
        assert.are.same({ "2", "3", "4" }, red.enviados)
    end)

    it("sin memoria para la tarea queda en la cola una sola vez y no gasta intentos", function()
        red.sin_memoria = 10
        log.send_to_ntfy("a")
        assert.are.equal(1, #log.alertas_pendientes)
        for _ = 1, 8 do disparar() end
        assert.are.equal(1, #log.alertas_pendientes)
        assert.are.equal(0, log.alertas_pendientes[1].intentos)
        red.sin_memoria = 0
        disparar()
        red.respuestas[1](200)
        assert.are.equal(0, #log.alertas_pendientes)
        assert.are.same({ "a" }, red.enviados)
    end)

    it("log.error manda la alerta antes que el log a Grafana", function()
        log.grafana = true
        _G.INICIALES, _G.SERVER = "XX", "http://grafana"
        log.error("se rompió")
        log.grafana = false
        assert.are.equal(1, #red.enviados)
        assert.truthy(red.enviados[1]:find("se rompió", 1, true))
        assert.falsy(red.enviados[1]:find("device=", 1, true)) -- es el de ntfy, no el de Grafana
    end)
end)
