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
_G.http = { post = function() end }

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
