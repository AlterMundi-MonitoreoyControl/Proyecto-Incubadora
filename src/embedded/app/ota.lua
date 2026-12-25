-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-------------------------------------------------------------------------------------
-- Actualización remota de los .lua desde los releases de GitHub (doc/actualizacion-remota.md).
-- Solo se carga en modo actualización (modo_update.lua): en modo incubadora no entra en memoria y
-- la API la atiende ota_api.lua.
--
--   POST /ota/check     baja el manifiesto y compara el CRC32 de cada archivo con la copia activa
--                       cuerpo opcional {"version":"v3"}: un release puntual (pre-release) en lugar
--                       del último
--   GET  /ota           estado, versiones y archivos distintos
--   POST /ota/apply     llena la copia inactiva, la verifica, la marca en prueba y reinicia
--   POST /ota/rollback  vuelve a la otra copia y reinicia
--
-- Escribe solo en la copia inactiva: el firmware que está corriendo no se toca. La prueba y la
-- vuelta atrás las hace arranque.lua (no se actualiza a distancia). El repositorio está fijo acá:
-- desde la red solo se puede elegir la versión, no el origen.
-------------------------------------------------------------------------------------
local ota = {
	REPO          = "https://github.com/AlterMundi-MonitoreoyControl/Proyecto-Incubadora/releases",
	origen        = nil,       -- de dónde bajó el último check (REPO o el servidor que pasó la app)
	PASO          = 1024,      -- bytes por vuelta de tmr al calcular CRC32 o copiar
	PAUSA         = 20,        -- ms entre pasos; menos de 10 ms es 0 ticks (FREERTOS_HZ=100) y la placa se reinicia
	MAX_MANIFIESTO = 8 * 1024,
	ESPERA_REINICIO = 1000,    -- ms: deja salir la respuesta HTTP antes de reiniciar
	INTENTOS      = 3,         -- veces que se intenta empezar cada descarga si falta memoria
	ESPERA_REINTENTO = 3000,   -- ms entre esos intentos

	estado        = "idle",    -- idle checking available up_to_date downloading verifying restarting error
	manifiesto    = nil,
	cambios       = nil,       -- archivos del manifiesto que difieren de la copia activa
	progreso      = nil,       -- {archivo=, hechos=, total=}
	error         = nil,
	ocupado       = false,
}

-------------------------------------------------------------------------------------
-- CRC32 (el mismo que zlib.crc32 en el CI). Con el módulo bit de NodeMCU, que devuelve
-- enteros de 32 bits con signo: el resultado se normaliza con % 2^32.
-------------------------------------------------------------------------------------
local tabla

local function crear_tabla()
	tabla = {}
	for i = 0, 255 do
		local c = i
		for _ = 1, 8 do
			if bit.band(c, 1) == 1 then
				c = bit.bxor(bit.rshift(c, 1), 0xEDB88320)
			else
				c = bit.rshift(c, 1)
			end
		end
		tabla[i] = c
	end
end

function ota.crc32_parcial(crc, datos)
	if not tabla then crear_tabla() end
	for i = 1, #datos do
		crc = bit.bxor(bit.rshift(crc, 8), tabla[bit.band(bit.bxor(crc, datos:byte(i)), 0xFF)])
	end
	return crc
end

ota.CRC_INICIAL = 0xFFFFFFFF

function ota.crc32_hex(crc)
	local n = bit.bnot(crc) % 4294967296
	-- en dos mitades: %x con números de más de 31 bits no es portable en Lua 5.1
	return string.format("%04x%04x", math.floor(n / 65536), n % 65536)
end

function ota.crc32(texto)
	return ota.crc32_hex(ota.crc32_parcial(ota.CRC_INICIAL, texto))
end

-------------------------------------------------------------------------------------
-- utilidades
-------------------------------------------------------------------------------------
local function arranque()
	return package.loaded.arranque
end

local function ruta(nombre)
	local a = arranque()
	return ((a and a.dir) or "") .. nombre
end

-- ejecuta fn(item, siguiente) para cada elemento, uno por vuelta de tmr, y después fin()
local function en_serie(lista, fn, fin)
	local i = 0
	local function siguiente()
		i = i + 1
		-- lo leído del archivo anterior es basura: liberarlo antes de seguir
		collectgarbage("collect")
		if i > #lista then
			return fin()
		end
		local t = tmr.create()
		t:alarm(ota.PAUSA, tmr.ALARM_SINGLE, function() fn(lista[i], siguiente) end)
	end
	siguiente()
end

-- CRC32 y tamaño de un archivo, de a PASO bytes por vuelta de tmr; fin(nil) si no existe
function ota.crc32_archivo(nombre, fin)
	local f = io.open(ruta(nombre), "rb")
	if not f then
		return fin(nil)
	end
	local crc, n = ota.CRC_INICIAL, 0
	-- SINGLE rearmado y no AUTO: si un paso tarda más que PAUSA, los disparos de un AUTO se
	-- acumulan en la cola del firmware y después de unregister usan el timer ya liberado (PANIC)
	local t = tmr.create()
	local function paso()
		local d = f:read(ota.PASO)
		if d then
			crc, n = ota.crc32_parcial(crc, d), n + #d
			t:alarm(ota.PAUSA, tmr.ALARM_SINGLE, paso)
			return
		end
		f:close()
		fin(ota.crc32_hex(crc), n)
	end
	t:alarm(ota.PAUSA, tmr.ALARM_SINGLE, paso)
end

local function copiar(origen, destino)
	local fi = io.open(ruta(origen), "rb")
	local fo = fi and io.open(ruta(destino), "wb")
	if not fo then
		if fi then fi:close() end
		return false
	end
	while true do
		local d = fi:read(ota.PASO)
		if not d then break end
		fo:write(d)
	end
	fi:close()
	fo:close()
	return true
end

-- baja url a un archivo (destino) o a memoria (destino nil, hasta max bytes); fin(ok, dato).
-- Si no puede empezar la descarga (sin memoria para la tarea HTTP: "cannot create rtos task") lo
-- reintenta INTENTOS veces y después llama a fin(false): sin esto la OTA quedaba "downloading"
-- para siempre, porque ese error no lo ve nadie más.
-- esperado: tamaño del archivo; una descarga cortada también informa 200.
function ota.bajar(url, destino, fin, max, intento, esperado)
	intento = intento or 1
	local f
	if destino then
		f = io.open(ruta(destino), "wb")
		if not f then
			return fin(false, "no se pudo abrir " .. destino)
		end
	end
	local partes, n = {}, 0
	-- la tarea HTTP necesita un bloque continuo de ~4 KB: juntar antes lo que Lua dejó libre
	collectgarbage("collect")
	local c = http.createConnection(url, http.GET, { async = true, timeout = 20000 })
	c:on("data", function(codigo, d)
		if codigo ~= 200 then -- cuerpo de la redirección: no es el archivo
			return
		end
		n = n + #d
		if f then
			f:write(d)
		elseif n <= max then
			partes[#partes + 1] = d
		end
	end)
	c:on("complete", function(codigo)
		if f then f:close() end
		ota._conexion = nil
		if codigo ~= 200 then
			return fin(false, "http " .. tostring(codigo) .. " " .. url)
		end
		if not f and n > max then
			return fin(false, "respuesta demasiado grande: " .. url)
		end
		if esperado and n ~= esperado then
			if intento >= ota.INTENTOS then
				return fin(false, "descarga incompleta (" .. n .. "/" .. esperado .. ") " .. url)
			end
			print("[OTA] descarga incompleta (" .. n .. "/" .. esperado .. ") " .. url .. ", reintento")
			tmr.create():alarm(ota.ESPERA_REINTENTO, tmr.ALARM_SINGLE, function()
				ota.bajar(url, destino, fin, max, intento + 1, esperado)
			end)
			return
		end
		fin(true, f and n or table.concat(partes))
	end)
	ota._conexion = c -- que el recolector no cierre la conexión a mitad de camino
	local ok, err = pcall(c.request, c)
	if ok then return end
	ota._conexion = nil
	if f then f:close() end
	collectgarbage("collect")
	if intento < ota.INTENTOS then
		print("[OTA] no se pudo empezar a bajar " .. url .. " (" .. tostring(err) .. "), reintento")
		tmr.create():alarm(ota.ESPERA_REINTENTO, tmr.ALARM_SINGLE, function()
			ota.bajar(url, destino, fin, max, intento + 1, esperado)
		end)
		return
	end
	fin(false, "no se pudo bajar " .. url .. ": " .. tostring(err))
end

local function fallar(mensaje)
	ota.estado, ota.error, ota.ocupado, ota.progreso = "error", mensaje, false, nil
	log.addError("ota", mensaje)
end

-- solo nombres planos .lua: el manifiesto no puede escribir fuera de la copia
local function manifiesto_valido(m)
	if type(m) ~= "table" or type(m.version) ~= "string" or not m.version:match("^[%w_.%-]+$")
		or type(m.files) ~= "table" or #m.files == 0 then
		return false
	end
	local hay_main = false
	for _, a in ipairs(m.files) do
		if type(a) ~= "table" or type(a.name) ~= "string" or not a.name:match("^[%w_%-]+%.lua$")
			or type(a.size) ~= "number" or type(a.crc32) ~= "string" or not a.crc32:match("^%x%x%x%x%x%x%x%x$") then
			return false
		end
		a.crc32 = a.crc32:lower()
		hay_main = hay_main or a.name == "main.lua"
	end
	return hay_main
end

-------------------------------------------------------------------------------------
-- @function check	baja el manifiesto y busca qué archivos difieren de la copia activa
-- @param version	nil: el último release; o el tag de un release puntual
-------------------------------------------------------------------------------------
-- origen: otro servidor con la misma estructura que REPO (/download/<versión>/<archivo>), por
-- ejemplo la app sirviendo un release que bajó antes. Lo usa también el apply que sigue.
function ota.check(version, origen)
	local a = arranque()
	if not a then return false, "sin arranque A/B" end
	if ota.ocupado then return false, "ocupado" end
	ota.ocupado, ota.estado, ota.error, ota.manifiesto, ota.cambios = true, "checking", nil, nil, nil
	ota.origen = origen or ota.REPO
	local url = version and (ota.origen .. "/download/" .. version .. "/manifest.json")
		or (ota.origen .. "/latest/download/manifest.json")
	ota.bajar(url, nil, function(ok, texto)
		if not ok then return fallar(texto) end
		local bien, m = pcall(sjson.decode, texto)
		if not (bien and manifiesto_valido(m)) then return fallar("manifiesto inválido") end
		local cambios = {}
		-- se calculan los CRC aunque la versión coincida: pudieron subir archivos por cable
		en_serie(m.files, function(archivo, siguiente)
			ota.crc32_archivo(a.copia .. "/" .. archivo.name, function(crc, n)
				if crc ~= archivo.crc32 or n ~= archivo.size then
					cambios[#cambios + 1] = archivo.name
				end
				siguiente()
			end)
		end, function()
			ota.manifiesto, ota.cambios = m, cambios
			local misma = a.version(a.copia).version == m.version
			ota.estado = (#cambios == 0 and misma) and "up_to_date" or "available"
			ota.ocupado = false
		end)
	end, ota.MAX_MANIFIESTO)
	return true
end

-------------------------------------------------------------------------------------
-- @function apply	llena la copia inactiva con la versión del manifiesto y la arranca en prueba
-- sin_hardware = true: la prueba no exige temperatura ni rotación (placa sin sensores o con uno roto)
-------------------------------------------------------------------------------------
function ota.apply(sin_hardware)
	local a = arranque()
	if not a then return false, "sin arranque A/B" end
	if ota.ocupado then return false, "ocupado" end
	if ota.estado ~= "available" or not ota.manifiesto then return false, "primero /ota/check" end
	if a.modo == "prueba" then return false, "hay una versión en prueba" end

	local m, activa = ota.manifiesto, a.copia
	local destino = a.otra(activa)
	local distintos = {}
	for _, nombre in ipairs(ota.cambios) do distintos[nombre] = true end
	ota.ocupado, ota.estado, ota.error = true, "downloading", nil

	-- la copia inactiva se vacía: no quedan archivos de otra versión
	for nombre in pairs(file.list()) do
		if nombre:sub(1, 2) == destino .. "/" then
			file.remove(ruta(nombre))
		end
	end

	local hechos = 0
	en_serie(m.files, function(archivo, siguiente)
		hechos = hechos + 1
		ota.progreso = { archivo = archivo.name, hechos = hechos, total = #m.files }
		local nuevo = destino .. "/" .. archivo.name
		if not distintos[archivo.name] then
			if not copiar(activa .. "/" .. archivo.name, nuevo) then
				return fallar("no se pudo copiar " .. archivo.name)
			end
			return siguiente()
		end
		ota.bajar(ota.origen .. "/download/" .. m.version .. "/" .. archivo.name, nuevo, function(ok, err)
			if not ok then return fallar(err) end
			siguiente()
		end, nil, nil, archivo.size)
	end, function()
		ota.estado, hechos = "verifying", 0
		en_serie(m.files, function(archivo, siguiente)
			hechos = hechos + 1
			ota.progreso = { archivo = archivo.name, hechos = hechos, total = #m.files }
			ota.crc32_archivo(destino .. "/" .. archivo.name, function(crc, n)
				if crc ~= archivo.crc32 or n ~= archivo.size then
					return fallar("verificación de " .. archivo.name .. ": " .. tostring(crc) .. "/" .. tostring(n))
				end
				siguiente()
			end)
		end, function()
			local f = io.open(ruta(destino .. "/version.json"), "w")
			if not f then return fallar("no se pudo escribir version.json") end
			f:write(sjson.encode({ version = m.version, sha = m.sha }))
			f:close()
			-- config.json de la copia activa, para restaurarla si se vuelve atrás
			a.guardar_config(activa)
			local e = a.estado
			e.prueba, e.motivo = destino, nil
			e.sin_hardware = sin_hardware == true or nil
			if not a.guardar_estado(e) then return fallar("no se pudo escribir boot.json") end
			ota.estado, ota.progreso = "restarting", nil
			print("[OTA] " .. m.version .. " en " .. destino .. "/: reinicia en prueba")
			tmr.create():alarm(ota.ESPERA_REINICIO, tmr.ALARM_SINGLE, function() node.restart() end)
		end)
	end)
	return true
end

-------------------------------------------------------------------------------------
-- @function rollback	vuelve a la otra copia (también durante la prueba) y reinicia
-------------------------------------------------------------------------------------
function ota.rollback()
	local a = arranque()
	if not a then return false, "sin arranque A/B" end
	if ota.ocupado then return false, "ocupado" end
	if not file.exists(ruta(a.otra(a.copia) .. "/" .. a.MAIN)) then
		return false, "la otra copia no tiene firmware"
	end
	ota.ocupado, ota.estado = true, "restarting"
	tmr.create():alarm(ota.ESPERA_REINICIO, tmr.ALARM_SINGLE, function() a.volver("manual") end)
	return true
end

function ota.info()
	local a = arranque()
	if not a then
		return { estado = "error", error = "sin arranque A/B" }
	end
	local e, m = a.estado or {}, ota.manifiesto
	return {
		estado     = ota.estado,
		activo     = a.copia,
		modo       = ota.modo or a.modo, -- "actualizacion" en modo_update.lua
		sin_hardware = a.modo == "prueba" and a.sin_hardware or nil,
		instalada  = a.version(a.copia),
		anterior   = a.version(a.otra(a.copia)),
		disponible = m and { version = m.version, sha = m.sha } or nil,
		cambios    = ota.cambios,
		progreso   = ota.progreso,
		error      = ota.error,
		ultimo     = e.ultimo,
		motivo     = e.motivo,
		rechazada  = e.rechazada,
	}
end

-------------------------------------------------------------------------------------
-- API
-------------------------------------------------------------------------------------
-- rutas HTTP en ota_api.lua, compartidas con el modo incubadora
function ota.init()
	require("ota_api").registrar(ota)
end

return ota
