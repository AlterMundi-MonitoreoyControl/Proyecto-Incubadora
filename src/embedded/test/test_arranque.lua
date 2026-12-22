-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

package.path = package.path .. ";../boot/?.lua"

local json = require("dkjson")

_G.sjson = {
    encode = function(t) return json.encode(t) end,
    decode = function(s)
        local obj, _, err = json.decode(s)
        if err then error(err) end
        return obj
    end
}

local function existe(p)
    local f = io.open(p, "r")
    if f then f:close() return true end
    return false
end

_G.file = {
    exists = existe,
    remove = function(p) os.remove(p) end,
    rename = function(a, b) return os.rename(a, b) ~= nil end,
}

-- reinicios y temporizadores simulados
local reinicios
_G.node = { restart = function() reinicios = reinicios + 1 end }
local timers
_G.tmr = {
    ALARM_AUTO = 1,
    create = function()
        local t = { activo = false }
        function t:register(_, _, fn) self.fn = fn end
        function t:start() self.activo = true end
        function t:unregister() self.activo = false end
        table.insert(timers, t)
        return t
    end
}

local dofile_real = _G.dofile
local path_real = package.path

local function escribir(p, contenido)
    local f = assert(io.open(p, "w"))
    f:write(contenido)
    f:close()
end

local function leer(p)
    local f = io.open(p, "r")
    if not f then return nil end
    local c = f:read("*a")
    f:close()
    return c
end

local function nuevo_arranque()
    package.loaded.arranque = nil
    package.path = path_real -- simula el reinicio: preparar() lo había cambiado
    _G.dofile = dofile_real
    local a = require("arranque")
    -- misma relación que en la placa: el máximo es una revisión después del mínimo
    a.PERIODO, a.TIEMPO_MINIMO, a.TIEMPO_MAXIMO = 10, 30, 40
    return a
end

-- log falso, como lo deja el firmware después de cargar
local function log_falso()
    local l = { errors = { temperature = {}, rotation = {}, sensors = {}, wifi = {} },
        milestones = {}, listeners = {} }
    function l.on_error(fn) table.insert(l.listeners, fn) end
    function l.addError(tipo, msg) for _, fn in ipairs(l.listeners) do fn(tipo, msg) end end
    return l
end

describe("arranque A/B", function()
    local dir, a

    local function estado() return sjson.decode(leer(dir .. "boot.json")) end

    -- firmware de una copia: main.lua deja un log falso y anota qué copia corrió
    local function instalar(copia, version, main)
        os.execute("mkdir -p " .. dir .. copia)
        escribir(dir .. copia .. "/version.json", json.encode({ version = version }))
        escribir(dir .. copia .. "/main.lua", main or
            ("CORRIO = '" .. copia .. "'\n" ..
             "package.loaded.log = LOG_FALSO\n" ..
             "dofile('credentials.lua')"))
    end

    local function tic(n)
        for _ = 1, n or 1 do
            for _, t in ipairs(timers) do
                if t.activo then t.fn(t) end
            end
        end
    end

    before_each(function()
        dir = os.tmpname()
        os.remove(dir)
        os.execute("mkdir -p " .. dir)
        dir = dir .. "/"
        reinicios, timers = 0, {}
        _G.CORRIO, _G.CREDENCIALES = nil, nil
        _G.LOG_FALSO = log_falso()
        _G.dofile = dofile_real
        package.path = path_real
        package.loaded.log = nil
        escribir(dir .. "credentials.lua", "CREDENCIALES = true")
        escribir(dir .. "config.json", json.encode({ rotation_enabled = true, v = "A" }))
        instalar("A", "1.1")
        a = nuevo_arranque()
        a.dir = dir
    end)

    after_each(function()
        _G.dofile = dofile_real
        package.path = path_real
        os.execute("rm -rf " .. dir)
    end)

    it("sin boot.json arranca A en modo normal y encuentra credentials.lua en la raíz", function()
        assert.is_true(a.iniciar())
        assert.are.equal("A", CORRIO)
        assert.is_true(CREDENCIALES)
        assert.are.equal("normal", a.modo)
        assert.are.equal(0, #timers)
    end)

    it("borra la marca de prueba antes de correr la copia nueva", function()
        instalar("B", "1.2", "CORRIO = 'B'; ESTADO_AL_CORRER = sjson.decode(io.open('" ..
            dir .. "boot.json'):read('*a'))")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        assert.are.equal("B", CORRIO)
        assert.is_nil(ESTADO_AL_CORRER.prueba)
        assert.are.equal("B", ESTADO_AL_CORRER.probando)
        assert.are.equal("A", ESTADO_AL_CORRER.activo)
    end)

    it("si se reinicia durante la prueba, el próximo arranque vuelve a A y restaura la config", function()
        instalar("B", "1.2")
        a.guardar_config("A")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        escribir(dir .. "config.json", json.encode({ v = "migrada por B" }))

        -- corte de luz: arranca de nuevo
        a = nuevo_arranque(); a.dir = dir
        a.iniciar()
        assert.are.equal("A", CORRIO)
        local e = estado()
        assert.are.equal("A", e.activo)
        assert.are.equal("rollback", e.ultimo)
        assert.are.equal("reinicio_en_prueba", e.motivo)
        assert.are.equal("1.2", e.rechazada)
        assert.are.equal("A", sjson.decode(leer(dir .. "config.json")).v)
    end)

    it("confirma B cuando llegan todos los hitos y pasó el tiempo mínimo (sin temperatura_ok)", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1, rotacion_ok = 1 }
        tic(2)
        assert.are.equal("A", estado().activo) -- todavía no pasó el tiempo mínimo
        tic(1)
        local e = estado()
        assert.are.equal("B", e.activo)
        assert.is_nil(e.probando)
        assert.are.equal("ok", e.ultimo)
        assert.are.equal(0, reinicios)
    end)

    it("reinicia si se vence el tiempo sin todos los hitos", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1 }
        tic(6)
        assert.are.equal(1, reinicios)
        assert.are.equal("timeout: faltan rotacion_ok", estado().motivo)
        assert.are.equal("B", estado().probando)
    end)

    it("vuelve atrás en la revisión siguiente al mínimo si falta un hito", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1 }
        tic(3) -- llegó al mínimo sin rotacion_ok: todavía espera una revisión
        assert.are.equal(0, reinicios)
        tic(1)
        assert.are.equal(1, reinicios)
        assert.are.equal("timeout: faltan rotacion_ok", estado().motivo)
        assert.are.equal("A", estado().activo)
    end)

    it("un hito que llega en la última revisión todavía confirma", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1 }
        tic(3)
        LOG_FALSO.milestones.rotacion_ok = 1
        tic(1)
        assert.are.equal(0, reinicios)
        assert.are.equal("B", estado().activo)
        assert.are.equal("ok", estado().ultimo)
    end)

    it("no exige la rotación si el usuario la desactivó en config.json", function()
        escribir(dir .. "config.json", json.encode({ rotation_enabled = false }))
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1 }
        tic(3)
        assert.are.equal("B", estado().activo)
    end)

    it("los errores de temperatura que dependen del clima no hacen volver atrás", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        for _, mensaje in ipairs({
            "[T] temperature too high: 40",
            "[T] temperature too low: 20",
            "[T] temperature is not increasing enough..: 37.5  <  37.4",
            "[T] temperature is not changing",
            "temperature is out of range T:90",
        }) do
            LOG_FALSO.addError("temperature", mensaje)
        end
        assert.are.equal(0, reinicios)
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1, rotacion_ok = 1 }
        tic(3)
        assert.are.equal("B", estado().activo)
        assert.are.equal("ok", estado().ultimo)
    end)

    for _, mensaje in ipairs({
        "temperature > max_temp and resistor is on",
        "temperature < M.min_temp and resistor is off",
    }) do
        it("vuelve atrás si la resistencia no sigue la lectura: " .. mensaje, function()
            instalar("B", "1.2")
            a.guardar_estado({ activo = "A", prueba = "B" })
            a.iniciar()
            LOG_FALSO.addError("temperature", mensaje)
            assert.are.equal(1, reinicios)
            assert.are.equal("temperature: " .. mensaje, estado().motivo)
        end)
    end

    it("un error crítico reportado por el firmware reinicia en el momento", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        LOG_FALSO.addError("wifi", "sin red")
        LOG_FALSO.addError("temperature", "[T] temperature too low: 20")
        assert.are.equal(0, reinicios)
        LOG_FALSO.addError("rotation", "[R] rotation error ----- sensors not activated after rotation")
        assert.are.equal(1, reinicios)
        assert.are.equal("rotation: [R] rotation error ----- sensors not activated after rotation", estado().motivo)
        LOG_FALSO.addError("sensors", "otro")
        assert.are.equal(1, reinicios)
    end)

    it("detecta errores críticos registrados mientras cargaba el firmware", function()
        instalar("B", "1.2")
        LOG_FALSO.errors.sensors = { "Failed to start bme,123" }
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        assert.are.equal(1, reinicios)
        assert.are.equal("sensors: Failed to start bme,123", estado().motivo)
    end)

    it("prueba sin_hardware: ignora sensores, temperatura y rotación y se confirma", function()
        instalar("B", "1.2")
        LOG_FALSO.errors.sensors = { "Failed to start bme,123" }
        a.guardar_estado({ activo = "A", prueba = "B", sin_hardware = true })
        a.iniciar()
        LOG_FALSO.addError("temperature", "temperature > max_temp and resistor is on")
        LOG_FALSO.addError("rotation", "sin sensores")
        assert.are.equal(0, reinicios)
        assert.is_nil(estado().sin_hardware) -- no alcanza a la próxima prueba
        LOG_FALSO.milestones = { api_ok = 1, ota_ok = 1 }
        tic(2)
        assert.are.equal("A", estado().activo) -- el tiempo mínimo se respeta igual
        tic(1)
        assert.are.equal("B", estado().activo)
        assert.are.equal("ok", estado().ultimo)
    end)

    it("prueba sin_hardware: igual exige que funcionen la API y la actualización", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "A", prueba = "B", sin_hardware = true })
        a.iniciar()
        LOG_FALSO.milestones = { api_ok = 1 }
        tic(6)
        assert.are.equal(1, reinicios)
        assert.are.equal("timeout: faltan ota_ok", estado().motivo)
    end)

    it("un error de carga en B reinicia y el próximo arranque vuelve a A", function()
        instalar("B", "1.2", "error('sintaxis rota')")
        a.guardar_estado({ activo = "A", prueba = "B" })
        a.iniciar()
        assert.are.equal(1, reinicios)
        assert.truthy(estado().motivo:find("error_carga", 1, true))
        a = nuevo_arranque(); a.dir = dir
        a.iniciar()
        assert.are.equal("A", CORRIO)
        assert.are.equal("A", estado().activo)
    end)

    it("vuelta atrás manual después de confirmar", function()
        instalar("B", "1.2")
        a.guardar_config("A")
        a.guardar_estado({ activo = "B" })
        a.iniciar()
        assert.are.equal("B", CORRIO)
        escribir(dir .. "config.json", json.encode({ v = "B" }))
        assert.is_true(a.volver())
        local e = estado()
        assert.are.equal("A", e.activo)
        assert.are.equal("manual", e.motivo)
        assert.are.equal("1.2", e.rechazada)
        assert.are.equal("A", sjson.decode(leer(dir .. "config.json")).v)
        assert.are.equal(1, reinicios)
    end)

    it("al volver atrás conserva las fechas y estadísticas de las bandejas cargadas después", function()
        escribir(dir .. "config.json", json.encode({ v = "A", max_temp = 37.5,
            tray_one_date = 0, tray_one_colocados = -1 }))
        instalar("B", "1.2")
        a.guardar_config("A")
        a.guardar_estado({ activo = "B" })
        a.iniciar()
        -- con B: el usuario carga un lote y B migra la config
        escribir(dir .. "config.json", json.encode({ v = "migrada por B", max_temp = 38,
            tray_one_date = 1765700000, tray_one_colocados = 30, tray_two_nacidos = 12 }))
        assert.is_true(a.volver())
        local c = sjson.decode(leer(dir .. "config.json"))
        assert.are.equal("A", c.v)                 -- la configuración vuelve a la de A
        assert.are.equal(37.5, c.max_temp)
        assert.are.equal(1765700000, c.tray_one_date) -- los datos del lote se conservan
        assert.are.equal(30, c.tray_one_colocados)
        assert.are.equal(12, c.tray_two_nacidos)
        assert.is_nil(leer(dir .. "config.json.tmp"))
    end)

    it("si config.json actual no se puede leer, restaura la copia tal cual", function()
        a.guardar_config("A")
        escribir(dir .. "config.json", "{roto")
        assert.is_true(a.restaurar_config("A"))
        assert.are.equal("A", sjson.decode(leer(dir .. "config.json")).v)
    end)

    it("recupera config.json del .tmp si se cortó la luz al restaurarla", function()
        os.remove(dir .. "config.json")
        escribir(dir .. "config.json.tmp", json.encode({ v = "restaurada" }))
        a.iniciar()
        assert.are.equal("restaurada", sjson.decode(leer(dir .. "config.json")).v)
        assert.is_nil(leer(dir .. "config.json.tmp"))
    end)

    it("no vuelve atrás si la otra copia no tiene firmware", function()
        a.iniciar()
        assert.is_false(a.volver())
        assert.are.equal(0, reinicios)
    end)

    it("usa boot.json.tmp si se cortó la luz al guardar", function()
        escribir(dir .. "boot.json.tmp", json.encode({ activo = "B" }))
        instalar("B", "1.2")
        a.iniciar()
        assert.are.equal("B", CORRIO)
    end)

    it("si la copia activa no tiene main.lua arranca la otra", function()
        instalar("B", "1.2")
        a.guardar_estado({ activo = "B" })
        os.remove(dir .. "B/main.lua")
        a.iniciar()
        assert.are.equal("A", CORRIO)
    end)
end)
