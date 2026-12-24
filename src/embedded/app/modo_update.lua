-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-------------------------------------------------------------------------------------
-- Modo actualización (ver ota_api.lua): main.lua lo corre en lugar de incubatorController.lua
-- cuando POST /ota/check dejó un pedido. No controla la temperatura ni manda datos:
-- credentials.lua ya dejó los pines en estado seguro. Levanta el WiFi, el servidor web y
-- ota.lua, hace el check pedido (o espera que lo repita la app, si el servidor es el teléfono) y
-- espera POST /ota/apply, que termina reiniciando en prueba.
--
-- El pedido se borra al entrar: si algo falla y la placa se reinicia, vuelve a modo incubadora.
-- Si el check falla, ya estaba actualizada o nadie pide /ota/apply en 10 minutos, deja el motivo
-- en ota_resultado.json (lo muestra GET /ota en modo incubadora) y reinicia en modo incubadora.
-------------------------------------------------------------------------------------
log = require("log")
local api = require("ota_api")

local pedido = api.leer_json(api.PEDIDO) or {}
api.borrar(api.PEDIDO)
print("[OTA] modo actualización: " .. tostring(pedido.version or "última versión") ..
	" de " .. tostring(pedido.url or "GitHub"))

local WiFi, ota

local function volver(motivo)
	if motivo ~= "" then api.escribir_json(api.RESULTADO, { error = motivo }) end
	print("[OTA] vuelve a modo incubadora" .. (motivo ~= "" and (": " .. motivo) or ""))
	node.restart()
end

-- El check sale en cuanto hay red: con IP en el WiFi de la casa, o a los 30 s igual.
-- Si el servidor es el teléfono conectado al AP de la placa (192.168.16.x), no: al reiniciar,
-- el AP se apaga y el teléfono se pasa a otra red. La app repite POST /ota/check cuando vuelve
-- a conectarse, con la IP que tenga entonces. Mientras tanto corre el plazo de MAX_UPDATE_MS.
local REVISION_MS = 5000
local function vigilar()
	local transcurrido, fin = 0, nil
	local pedido_hecho = (pedido.url or ""):find("//192%.168%.16%.") ~= nil
	if pedido_hecho then print("[OTA] modo actualización: espera el check de la app") end
	local revision = tmr.create()
	revision:alarm(REVISION_MS, tmr.ALARM_AUTO, function()
		transcurrido = transcurrido + REVISION_MS
		if not pedido_hecho and (WiFi.online == 1 or transcurrido >= 30000) then
			pedido_hecho = true
			print("[OTA] modo actualización: check")
			local ok, err = ota.check(pedido.version, pedido.url)
			if not ok then ota.estado, ota.error = "error", err end
		end
		if ota.estado == "error" or ota.estado == "up_to_date" then
			fin = fin or transcurrido
		else
			fin = nil
		end
		local motivo = api.revisar_update(ota, transcurrido, fin and (transcurrido - fin) or 0)
		if motivo then
			revision:unregister()
			volver(motivo)
		end
	end)
end

-- Cada paso en su propio callback de timer, que corre con el stack casi vacío: encadenados desde
-- el arranque (init.lua -> arranque -> main.lua -> acá) desbordaban la tarea de Lua (8 KB).
local function despues(fn)
	tmr.create():alarm(50, tmr.ALARM_SINGLE, fn)
end

despues(function()
	print("[OTA] modo actualización: WiFi")
	-- igual que en modo incubadora: wifiinit arranca solo y la red sale de config.json
	WiFi = require("wifiinit")
	despues(function()
		local config = api.leer_json("config.json") or {}
		WiFi:on_change({ ssid = config.ssid, passwd = config.passwd })
		despues(function()
			print("[OTA] modo actualización: servidor web y ota.lua")
			httpd.start({ webroot = "web", auto_index = httpd.INDEX_ALL, max_handlers = 32 })
			ota = require("ota")
			ota.modo = "actualizacion"
			ota.init()
			vigilar()
		end)
	end)
end)
