-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

package.path = package.path .. ";../app/?.lua;../boot/?.lua"

local json = require("dkjson")

_G.sjson = {
    encode = function(t) return json.encode(t) end,
    decode = function(s)
        local obj, _, err = json.decode(s)
        if err or obj == nil then error(err or "json vacío") end
        return obj
    end
}

-- módulo bit de NodeMCU, en Lua puro (Lua 5.1 de escritorio no lo trae)
local function u32(x) return x % 4294967296 end
local function op(a, b, f)
    a, b = u32(a), u32(b)
    local r, p = 0, 1
    for _ = 1, 32 do
        local x, y = a % 2, b % 2
        if f(x, y) then r = r + p end
        a, b, p = (a - x) / 2, (b - y) / 2, p * 2
    end
    return r
end
_G.bit = {
    band = function(a, b) return op(a, b, function(x, y) return x == 1 and y == 1 end) end,
    bxor = function(a, b) return op(a, b, function(x, y) return x ~= y end) end,
    rshift = function(a, n) return math.floor(u32(a) / 2 ^ n) end,
    bnot = function(a) return 4294967295 - u32(a) end,
}

-- temporizadores: se ejecutan con correr()
local pendientes = {}
_G.tmr = {
    ALARM_SINGLE = 0, ALARM_AUTO = 1,
    create = function()
        local t = {}
        function t:alarm(ms, modo, fn)
            assert(ms >= 10, "en la placa un timer de menos de 10 ms (1 tick) la reinicia")
            assert(modo == 0 or ms >= 1000, "un timer AUTO rápido acumula disparos que siguen vivos después de unregister")
            self.modo, self.fn, self.activo = modo, fn, true; pendientes[#pendientes + 1] = self
        end
        function t:unregister() self.activo = false end
        return t
    end
}
local function correr()
    for _ = 1, 100000 do
        local t = table.remove(pendientes, 1)
        if not t then return end
        if t.activo then
            if t.modo == 0 then t.activo = false end
            t.fn(t)
            if t.activo then pendientes[#pendientes + 1] = t end
        end
    end
    error("los temporizadores no terminan")
end

-- GitHub simulado: url -> contenido. latest/download responde primero el cuerpo de la 302.
local SERVIDOR, pedidos = {}, {}
local cortadas = 0 -- cuántas descargas de .lua más llegan a la mitad, con 200
local sin_memoria = 0 -- cuántas veces más request() falla como en la placa sin memoria
_G.http = {
    GET = "GET",
    createConnection = function(url)
        local c, cb = {}, {}
        function c:on(ev, fn) cb[ev] = fn end
        function c:request()
            if sin_memoria > 0 then
                sin_memoria = sin_memoria - 1
                error("cannot create rtos task")
            end
            pedidos[#pedidos + 1] = url
            tmr.create():alarm(10, 0, function()
                local cuerpo = SERVIDOR[url]
                if url:find("/latest/", 1, true) then cb.data(302, "<html>redirect</html>") end
                if not cuerpo then return cb.complete(404) end
                if cortadas > 0 and url:find("%.lua$") then
                    cortadas = cortadas - 1
                    cuerpo = cuerpo:sub(1, math.floor(#cuerpo / 2))
                end
                for i = 1, #cuerpo, 512 do cb.data(200, cuerpo:sub(i, i + 511)) end
                cb.complete(200)
            end)
        end
        return c
    end
}

local reinicios
_G.node = { restart = function() reinicios = reinicios + 1 end }

local dir
local function existe(p) local f = io.open(p, "r") if f then f:close() return true end return false end
_G.file = {
    exists = existe,
    remove = function(p) os.remove(p) end,
    rename = function(a, b) return os.rename(a, b) ~= nil end,
    list = function()
        local t = {}
        local p = io.popen("cd " .. dir .. " && find . -type f")
        for l in p:lines() do t[l:sub(3)] = 1 end
        p:close()
        return t
    end,
}

local errores, hitos, rutas
_G.log = {
    addError = function(tipo, m) errores[#errores + 1] = tipo .. ": " .. m end,
    milestone = function(h) hitos[h] = true end,
}
_G.httpd = { GET = "GET", POST = "POST", dynamic = function(m, r, fn) rutas[m .. " " .. r] = fn end }

local function escribir(p, c) local f = assert(io.open(dir .. p, "w")) f:write(c) f:close() end
local function leer(p) local f = io.open(dir .. p, "r") if not f then return nil end local c = f:read("*a") f:close() return c end

local REPO = "https://github.com/AlterMundi-MonitoreoyControl/Proyecto-Incubadora/releases"

describe("ota", function()
    local ota, a, release

    -- publica un release como lo hace el CI: los archivos y el manifiesto
    local function publicar(version, archivos, ultimo)
        local m = { version = version, sha = "abc", files = {} }
        for _, n in ipairs({ "main.lua", "incubator.lua", "ota.lua" }) do
            if archivos[n] then
                m.files[#m.files + 1] = { name = n, size = #archivos[n], crc32 = ota.crc32(archivos[n]) }
                SERVIDOR[REPO .. "/download/" .. version .. "/" .. n] = archivos[n]
            end
        end
        SERVIDOR[REPO .. "/download/" .. version .. "/manifest.json"] = json.encode(m)
        if ultimo then SERVIDOR[REPO .. "/latest/download/manifest.json"] = json.encode(m) end
        return m
    end

    before_each(function()
        dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p " .. dir .. "/A " .. dir .. "/B")
        dir = dir .. "/"
        pendientes, SERVIDOR, pedidos, reinicios, errores, hitos, rutas = {}, {}, {}, 0, {}, {}, {}
        sin_memoria = 0
        package.loaded.arranque, package.loaded.ota, package.loaded.ota_api = nil, nil, nil
        a = require("arranque")
        a.dir = dir
        ota = require("ota")
        ota.ESPERA_REINICIO = 10

        -- placa con la versión v2 confirmada en A
        release = { ["main.lua"] = "dofile('x')", ["incubator.lua"] = string.rep("incubadora v2\n", 300),
            ["ota.lua"] = "-- ota v2" }
        for n, c in pairs(release) do escribir("A/" .. n, c) end
        escribir("A/version.json", json.encode({ version = "v2" }))
        escribir("config.json", json.encode({ max_temp = 37.5 }))
        a.guardar_estado({ activo = "A", ultimo = "ok" })
        a.estado, a.copia, a.modo = a.leer_estado(), "A", "normal"
    end)

    after_each(function() os.execute("rm -rf " .. dir) end)

    it("CRC32 igual al de zlib", function()
        assert.are.equal("cbf43926", ota.crc32("123456789"))
        assert.are.equal("00000000", ota.crc32(""))
        local hecho
        escribir("A/x.lua", string.rep("0123456789", 500))
        ota.crc32_archivo("A/x.lua", function(crc, n) hecho = { crc, n } end)
        correr()
        assert.are.same({ ota.crc32(string.rep("0123456789", 500)), 5000 }, hecho)
    end)

    it("check: encuentra los archivos que cambiaron en el último release", function()
        publicar("v3", { ["main.lua"] = release["main.lua"], ["incubator.lua"] = "incubadora v3",
            ["ota.lua"] = release["ota.lua"] }, true)
        assert.is_true(ota.check())
        correr()
        assert.are.equal(REPO .. "/latest/download/manifest.json", pedidos[1])
        assert.are.equal("available", ota.estado)
        assert.are.same({ "incubator.lua" }, ota.cambios)
        assert.are.equal("v3", ota.info().disponible.version)
        assert.are.equal("v2", ota.info().instalada.version)
    end)

    it("check con versión: pide ese release y no el último", function()
        publicar("v3", { ["main.lua"] = "main v3" })
        ota.check("v3")
        correr()
        assert.are.equal(REPO .. "/download/v3/manifest.json", pedidos[1])
        assert.are.equal("available", ota.estado)
    end)

    it("check: up_to_date si la versión y todos los archivos coinciden", function()
        publicar("v2", release, true)
        ota.check()
        correr()
        assert.are.equal("up_to_date", ota.estado)
        assert.are.same({}, ota.cambios)
    end)

    it("check: rechaza un manifiesto con nombres que salen de la copia", function()
        SERVIDOR[REPO .. "/latest/download/manifest.json"] = json.encode({ version = "v3",
            files = { { name = "main.lua", size = 1, crc32 = "00000000" },
                { name = "../init.lua", size = 1, crc32 = "00000000" } } })
        ota.check()
        correr()
        assert.are.equal("error", ota.estado)
        assert.are.equal("manifiesto inválido", ota.error)
    end)

    it("check: error si no hay release", function()
        ota.check()
        correr()
        assert.are.equal("error", ota.estado)
        assert.truthy(ota.error:find("http 404", 1, true))
    end)

    it("apply: llena B (copia lo igual, baja lo nuevo), la marca en prueba y reinicia", function()
        local nuevo = string.rep("incubadora v3\n", 400)
        publicar("v3", { ["main.lua"] = release["main.lua"], ["incubator.lua"] = nuevo,
            ["ota.lua"] = release["ota.lua"] }, true)
        escribir("B/viejo.lua", "de otra versión")
        ota.check(); correr()
        pedidos = {}
        assert.is_true(ota.apply())
        correr()
        assert.are.same({ REPO .. "/download/v3/incubator.lua" }, pedidos) -- solo lo que cambió
        assert.are.equal(nuevo, leer("B/incubator.lua"))
        assert.are.equal(release["main.lua"], leer("B/main.lua"))
        assert.is_nil(leer("B/viejo.lua"))
        assert.are.equal("v3", sjson.decode(leer("B/version.json")).version)
        local e = sjson.decode(leer("boot.json"))
        assert.are.equal("A", e.activo)
        assert.are.equal("B", e.prueba)
        assert.are.equal(37.5, sjson.decode(leer("config.json.A")).max_temp)
        assert.are.equal(1, reinicios)
        -- la copia activa no se tocó
        assert.are.equal(release["incubator.lua"], leer("A/incubator.lua"))
    end)

    it("apply: si un archivo llega distinto al manifiesto no marca la prueba ni reinicia", function()
        publicar("v3", { ["main.lua"] = "main v3", ["incubator.lua"] = "incubadora v3",
            ["ota.lua"] = release["ota.lua"] }, true)
        ota.check(); correr()
        SERVIDOR[REPO .. "/download/v3/incubator.lua"] = "incubadora v3 cortad"
        ota.apply(); correr()
        assert.are.equal("error", ota.estado)
        assert.truthy(ota.error:find("incubator.lua", 1, true))
        assert.is_nil(sjson.decode(leer("boot.json")).prueba)
        assert.are.equal(0, reinicios)
        assert.are.equal(1, #errores)
    end)

    it("apply: si falta memoria para empezar una descarga, reintenta y sigue", function()
        publicar("v3", { ["main.lua"] = "main v3", ["incubator.lua"] = "incubadora v3",
            ["ota.lua"] = release["ota.lua"] }, true)
        ota.check(); correr()
        sin_memoria = 2 -- falla dos veces y a la tercera hay memoria
        assert.is_true(ota.apply()); correr()
        assert.are.equal("restarting", ota.estado)
        assert.are.equal(1, reinicios)
    end)

    it("apply: si nunca hay memoria para bajar, termina con error y no queda colgada", function()
        publicar("v3", { ["main.lua"] = "main v3", ["incubator.lua"] = "incubadora v3",
            ["ota.lua"] = release["ota.lua"] }, true)
        ota.check(); correr()
        sin_memoria = 100
        ota.apply(); correr()
        assert.are.equal("error", ota.estado)
        assert.is_false(ota.ocupado)
        assert.truthy(ota.error:find("cannot create rtos task", 1, true))
        assert.is_nil(sjson.decode(leer("boot.json")).prueba)
        assert.are.equal(0, reinicios)
    end)

    it("apply: si una descarga llega cortada, la vuelve a pedir", function()
        publicar("v3", { ["main.lua"] = "main v3", ["ota.lua"] = release["ota.lua"] }, true)
        ota.check(); correr()
        cortadas = 2
        assert.is_true(ota.apply()); correr()
        assert.are.equal("restarting", ota.estado)
        assert.are.equal("main v3", leer("B/main.lua"))
        assert.are.equal(1, reinicios)
    end)

    it("apply: si siempre llega cortada, termina con error y no marca la prueba", function()
        publicar("v3", { ["main.lua"] = "main v3", ["ota.lua"] = release["ota.lua"] }, true)
        ota.check(); correr()
        cortadas = 100
        ota.apply(); correr()
        cortadas = 0
        assert.are.equal("error", ota.estado)
        assert.is_false(ota.ocupado)
        assert.truthy(ota.error:find("descarga incompleta", 1, true))
        assert.is_nil(sjson.decode(leer("boot.json")).prueba)
        assert.are.equal(0, reinicios)
    end)

    it("apply: no se puede sin check ni durante una prueba", function()
        assert.is_false(ota.apply())
        publicar("v3", { ["main.lua"] = "main v3" }, true)
        ota.check(); correr()
        a.modo = "prueba"
        local ok, err = ota.apply()
        assert.is_false(ok)
        assert.are.equal("hay una versión en prueba", err)
    end)

    it("rollback: vuelve a la otra copia si tiene firmware", function()
        local ok, err = ota.rollback()
        assert.is_false(ok)
        assert.are.equal("la otra copia no tiene firmware", err)
        escribir("B/main.lua", "main v1")
        escribir("B/version.json", json.encode({ version = "v1" }))
        assert.is_true(ota.rollback())
        assert.are.equal(0, reinicios) -- primero sale la respuesta
        correr()
        local e = sjson.decode(leer("boot.json"))
        assert.are.equal("B", e.activo)
        assert.are.equal("manual", e.motivo)
        assert.are.equal("v2", e.rechazada)
        assert.are.equal(1, reinicios)
    end)

    it("init registra la API y marca el hito ota_ok", function()
        ota.init()
        assert.is_true(hitos.ota_ok)
        publicar("v3", { ["main.lua"] = "main v3" })
        local r = rutas["POST /ota/check"]({ getbody = function() return '{"version":"v3"}' end })
        assert.are.equal("202 Accepted", r.status)
        correr()
        local info = sjson.decode(rutas["GET /ota"]().body)
        assert.are.equal("available", info.estado)
        assert.are.equal("A", info.activo)
        -- sin cuerpo: el último release
        rutas["POST /ota/check"]({ getbody = function() return nil end })
        correr()
        assert.are.equal(REPO .. "/latest/download/manifest.json", pedidos[#pedidos])
        assert.are.equal("409 Conflict", rutas["POST /ota/apply"]().status)
    end)

    it("check con url: baja manifiesto y archivos de ese servidor (la app), no de GitHub", function()
        ota.init()
        local m = publicar("v3", { ["main.lua"] = "main v3", ["incubator.lua"] = release["incubator.lua"],
            ["ota.lua"] = release["ota.lua"] })
        local APP = "http://192.168.16.2:8080"
        for _, f in ipairs(m.files) do
            SERVIDOR[APP .. "/download/v3/" .. f.name] = SERVIDOR[REPO .. "/download/v3/" .. f.name]
        end
        SERVIDOR[APP .. "/download/v3/manifest.json"] = SERVIDOR[REPO .. "/download/v3/manifest.json"]
        local r = rutas["POST /ota/check"]({ getbody = function() return '{"version":"v3","url":"' .. APP .. '/"}' end })
        assert.are.equal("202 Accepted", r.status)
        correr()
        assert.are.equal("available", ota.estado)
        pedidos = {}
        ota.apply(); correr()
        assert.are.same({ APP .. "/download/v3/main.lua" }, pedidos)
        assert.are.equal("main v3", leer("B/main.lua"))
        -- sin url vuelve a GitHub
        ota.ocupado = false
        rutas["POST /ota/check"]({ getbody = function() return nil end }); correr()
        assert.are.equal(REPO .. "/latest/download/manifest.json", pedidos[#pedidos])
        assert.are.equal("409 Conflict", rutas["POST /ota/check"]({ getbody = function()
            return '{"url":"file:///etc"}' end }).status)
    end)

    it("apply por la API: sin_hardware llega a boot.json solo si se pide", function()
        ota.init()
        for _, caso in ipairs({ { '{"sin_hardware":true}', true }, { "{}", nil }, { nil, nil } }) do
            publicar("v3", { ["main.lua"] = "main v3" }, true)
            a.modo, ota.ocupado = "normal", false
            ota.check(); correr()
            local r = rutas["POST /ota/apply"]({ getbody = function() return caso[1] end })
            assert.are.equal("202 Accepted", r.status)
            correr()
            local e = sjson.decode(leer("boot.json"))
            assert.are.equal("B", e.prueba)
            assert.are.equal(caso[2], e.sin_hardware)
        end
    end)
end)

describe("ota_api: modo incubadora y modo actualización", function()
    local api, a
    before_each(function()
        dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p " .. dir .. "/A " .. dir .. "/B")
        dir = dir .. "/"
        pendientes, reinicios, errores, hitos, rutas = {}, 0, {}, {}, {}
        package.loaded.arranque, package.loaded.ota, package.loaded.ota_api = nil, nil, nil
        a = require("arranque")
        a.dir = dir
        escribir("A/main.lua", "dofile('x')")
        escribir("A/version.json", json.encode({ version = "v2" }))
        a.guardar_estado({ activo = "A", ultimo = "ok" })
        a.estado, a.copia, a.modo = a.leer_estado(), "A", "normal"
        api = require("ota_api")
        api.ESPERA_REINICIO = 10
        api.init()
    end)
    after_each(function() os.execute("rm -rf " .. dir) end)

    local function pedir(ruta, cuerpo)
        return rutas[ruta]({ getbody = function() return cuerpo or "" end })
    end

    it("check guarda el pedido y reinicia en modo actualización", function()
        local r = pedir("POST /ota/check", '{"version":"v3","url":"http://192.168.16.2:8080/"}')
        assert.are.equal("202 Accepted", r.status)
        assert.are.equal("restarting", sjson.decode(r.body).estado)
        assert.are.same({ version = "v3", url = "http://192.168.16.2:8080" }, sjson.decode(leer("ota_pedido.json")))
        assert.are.equal(0, reinicios) -- primero sale la respuesta
        correr()
        assert.are.equal(1, reinicios)
        assert.is_true(hitos.ota_ok)
    end)

    it("durante una prueba no pasa a modo actualización", function()
        a.modo = "prueba"
        local r = pedir("POST /ota/check", '{"version":"v3"}')
        assert.are.equal("409 Conflict", r.status)
        assert.is_nil(leer("ota_pedido.json"))
        correr()
        assert.are.equal(0, reinicios)
    end)

    it("GET /ota muestra por qué no actualizó el modo actualización; un check nuevo lo borra", function()
        escribir("ota_resultado.json", json.encode({ error = "http 404" }))
        local info = sjson.decode(pedir("GET /ota").body)
        assert.are.equal("error", info.estado)
        assert.are.equal("http 404", info.error)
        assert.are.equal("v2", info.instalada.version)
        pedir("POST /ota/check", "{}")
        assert.is_nil(leer("ota_resultado.json"))
    end)

    it("apply pide primero el check; rollback vuelve a la otra copia", function()
        assert.are.equal("409 Conflict", pedir("POST /ota/apply", "{}").status)
        assert.are.equal("409 Conflict", pedir("POST /ota/rollback").status) -- B vacía
        escribir("B/main.lua", "dofile('x')")
        assert.are.equal("202 Accepted", pedir("POST /ota/rollback").status)
        correr()
        assert.are.equal(1, reinicios)
        assert.are.equal("B", sjson.decode(leer("boot.json")).activo)
    end)

    it("modo actualización: espera el apply y vuelve a modo incubadora si no llega o si falló", function()
        local ota = { estado = "available", ocupado = false }
        assert.is_nil(api.revisar_update(ota, 60000, 0))
        assert.truthy(api.revisar_update(ota, api.MAX_UPDATE_MS, 0):find("10 minutos", 1, true))
        ota.ocupado, ota.estado = true, "downloading"
        assert.is_nil(api.revisar_update(ota, api.MAX_UPDATE_MS * 2, 0)) -- bajando: no se corta
        ota.ocupado, ota.estado, ota.error = false, "error", "http 404"
        assert.is_nil(api.revisar_update(ota, 1000, 1000)) -- deja leer el error a la app
        assert.are.equal("http 404", api.revisar_update(ota, 1000, api.ESPERA_LECTURA))
        ota.estado = "up_to_date"
        assert.are.equal("", api.revisar_update(ota, 1000, api.ESPERA_LECTURA))
    end)
end)

