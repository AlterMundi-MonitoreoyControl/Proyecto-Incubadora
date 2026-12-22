-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-------------------------------------------------------------------------------------
-- API HTTP de la actualización remota, y la actualización en modo incubadora.
--
-- ota.lua ocupa ~10 KB de RAM y en modo incubadora no entra junto con el resto (las tareas HTTP
-- dejan de poder crearse): solo se carga en modo actualización (modo_update.lua). En modo
-- incubadora este módulo responde el estado y la vuelta atrás, y POST /ota/check guarda el pedido
-- y reinicia en modo actualización, donde ota.lua hace el check y espera POST /ota/apply.
--
--   GET  /ota           estado y versiones
--   POST /ota/check     {"version":"v3","url":"http://..."} (los dos opcionales)
--   POST /ota/apply     {"sin_hardware":true} opcional
--   POST /ota/rollback
--
-- registrar(motor) publica las rutas sobre un motor con check/apply/rollback/info: ota.lua en
-- modo actualización, o api.incu (abajo) en modo incubadora.
-------------------------------------------------------------------------------------
local api = {
	PEDIDO          = "ota_pedido.json",    -- {version, url}: lo lee y borra modo_update.lua
	RESULTADO       = "ota_resultado.json", -- {error}: por qué el modo actualización no actualizó
	ESPERA_REINICIO = 1000,                 -- ms: deja salir la respuesta HTTP antes de reiniciar
	reiniciando     = false,
}

local function arranque()
	return package.loaded.arranque
end

local function ruta(nombre)
	local a = arranque()
	return ((a and a.dir) or "") .. nombre
end

function api.leer_json(nombre)
	local f = io.open(ruta(nombre), "r")
	if not f then return nil end
	-- de a 256 bytes, como configurator.lua: f:read("*a") usa un búfer grande en el stack y en
	-- el arranque del modo actualización desbordaba la tarea de Lua (8 KB)
	local partes = {}
	while true do
		local d = f:read(256)
		if not d then break end
		partes[#partes + 1] = d
	end
	f:close()
	local ok, t = pcall(sjson.decode, table.concat(partes))
	return ok and type(t) == "table" and t or nil
end

function api.escribir_json(nombre, t)
	local f = io.open(ruta(nombre), "w")
	if not f then return false end
	f:write(sjson.encode(t))
	f:close()
	return true
end

function api.borrar(nombre)
	file.remove(ruta(nombre))
end

local function reiniciar(fn)
	api.reiniciando = true
	tmr.create():alarm(api.ESPERA_REINICIO, tmr.ALARM_SINGLE, fn)
end

-------------------------------------------------------------------------------------
-- motor del modo incubadora
-------------------------------------------------------------------------------------
local incu = {}
api.incu = incu

function incu.info()
	local a = arranque()
	if not a then return { estado = "error", error = "sin arranque A/B" } end
	local e = a.estado or {}
	local r = api.leer_json(api.RESULTADO) or {}
	return {
		estado       = api.reiniciando and "restarting" or (r.error and "error" or "idle"),
		activo       = a.copia,
		modo         = a.modo,
		sin_hardware = a.modo == "prueba" and a.sin_hardware or nil,
		instalada    = a.version(a.copia),
		anterior     = a.version(a.otra(a.copia)),
		error        = r.error,
		ultimo       = e.ultimo,
		motivo       = e.motivo,
		rechazada    = e.rechazada,
	}
end

-- guarda el pedido y reinicia en modo actualización
function incu.check(version, origen)
	local a = arranque()
	if not a then return false, "sin arranque A/B" end
	if api.reiniciando then return false, "ocupado" end
	-- reiniciar durante una prueba la haría volver atrás
	if a.modo == "prueba" then return false, "hay una versión en prueba" end
	if not api.escribir_json(api.PEDIDO, { version = version, url = origen }) then
		return false, "no se pudo guardar el pedido"
	end
	api.borrar(api.RESULTADO)
	print("[OTA] reinicia en modo actualización")
	reiniciar(function() node.restart() end)
	return true
end

function incu.apply()
	return false, "primero /ota/check"
end

function incu.rollback()
	local a = arranque()
	if not a then return false, "sin arranque A/B" end
	if api.reiniciando then return false, "ocupado" end
	if not file.exists(ruta(a.otra(a.copia) .. "/" .. a.MAIN)) then
		return false, "la otra copia no tiene firmware"
	end
	reiniciar(function() a.volver("manual") end)
	return true
end

-------------------------------------------------------------------------------------
-- rutas HTTP
-------------------------------------------------------------------------------------
-- cuerpo JSON del pedido; {} si no hay o no es válido
local function leer_cuerpo(req)
	local ok, cuerpo = pcall(function() return sjson.decode(req.getbody()) end)
	return ok and type(cuerpo) == "table" and cuerpo or {}
end

function api.registrar(motor)
	local function respuesta(ok, err)
		if ok then
			return { status = "202 Accepted", type = "application/json", body = sjson.encode(motor.info()) }
		end
		return { status = "409 Conflict", type = "application/json", body = sjson.encode({ error = err }) }
	end
	httpd.dynamic(httpd.GET, "/ota", function()
		return { status = "200 OK", type = "application/json", body = sjson.encode(motor.info()) }
	end)
	httpd.dynamic(httpd.POST, "/ota/check", function(req)
		local cuerpo = leer_cuerpo(req)
		local version, origen = cuerpo.version, cuerpo.url
		if type(version) ~= "string" or not version:match("^[%w_.%-]+$") then
			version = nil
		end
		if origen ~= nil then
			if type(origen) ~= "string" or not origen:match("^https?://[%w_.%-:]+[%w_.%-/]*$") then
				return respuesta(false, "url inválida")
			end
			origen = origen:gsub("/$", "")
		end
		return respuesta(motor.check(version, origen))
	end)
	httpd.dynamic(httpd.POST, "/ota/apply", function(req)
		return respuesta(motor.apply(leer_cuerpo(req).sin_hardware == true))
	end)
	httpd.dynamic(httpd.POST, "/ota/rollback", function() return respuesta(motor.rollback()) end)
	log.milestone("ota_ok")
end

-------------------------------------------------------------------------------------
-- modo actualización: qué hacer en cada revisión periódica de modo_update.lua.
-- Devuelve el motivo para dejar en ota_resultado.json y reiniciar en modo incubadora, o nil
-- para seguir esperando. "" = reiniciar sin error (ya estaba actualizada).
-------------------------------------------------------------------------------------
api.MAX_UPDATE_MS  = 10 * 60 * 1000 -- sin /ota/apply en este tiempo, vuelve a modo incubadora
api.ESPERA_LECTURA = 60 * 1000      -- deja que la app lea un error o "up_to_date" antes de volver

function api.revisar_update(ota, transcurrido_ms, desde_fin_ms)
	if ota.ocupado or ota.estado == "restarting" then return nil end
	if ota.estado == "error" or ota.estado == "up_to_date" then
		if desde_fin_ms >= api.ESPERA_LECTURA then
			return ota.estado == "error" and (ota.error or "error") or ""
		end
		return nil
	end
	if transcurrido_ms >= api.MAX_UPDATE_MS then
		return "no se pidió /ota/apply en " .. (api.MAX_UPDATE_MS / 60000) .. " minutos"
	end
	return nil
end

function api.init()
	api.registrar(incu)
end

return api
