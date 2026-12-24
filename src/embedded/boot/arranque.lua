-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-------------------------------------------------------------------------------------
-- Arranque estable con dos copias del firmware (A/ y B/) y prueba segura del nuevo.
-- Se instala por cable junto con init.lua y NO se actualiza a distancia.
-- Diseño completo en doc/actualizacion-remota.md.
--
-- boot.json:
--   activo     copia confirmada ("A" o "B")
--   prueba     copia a probar en el próximo arranque (la pone ota.lua)
--   probando   copia en prueba en este momento: si al arrancar sigue puesta, la prueba
--              no llegó al checkpoint y se vuelve a la copia activa
--   ultimo     "ok" | "rollback" | "cable"
--   motivo     por qué se volvió atrás
--   rechazada  versión que se descartó (para no volver a ofrecerla)
--
-- El guardián no tiene chequeos propios: escucha los errores que ya reporta el firmware
-- (log.on_error) y espera los hitos que el firmware marca cuando funciona (log.milestone).
-- Ante un error crítico solo reinicia: lo primero que corre el firmware es credentials.lua,
-- que deja los pines en estado seguro.
-------------------------------------------------------------------------------------
local M = {
	dir           = "",           -- prefijo de rutas; solo lo cambian los tests
	ESTADO        = "boot.json",
	CONFIG        = "config.json",
	MAIN          = "main.lua",
	PERIODO       = 10,           -- s entre revisiones del guardián
	TIEMPO_MINIMO = 10 * 60,      -- s que la copia nueva tiene que funcionar antes de confirmarse
	-- s: una revisión después del mínimo. Los hitos llegan en los primeros minutos: si a esta altura
	-- falta alguno, esperar más no sirve y se vuelve a la copia anterior.
	TIEMPO_MAXIMO = 10 * 60 + 10,
	-- No se exige temperatura_ok: cómo evoluciona la temperatura depende de afuera (invierno, calor,
	-- puerta abierta). De la temperatura se verifica que la decisión sea coherente (CRITICOS).
	HITOS         = { "api_ok", "ota_ok", "rotacion_ok" },
	-- hitos que dependen de sensores y motores: no se exigen en una prueba sin_hardware
	HITOS_HARDWARE = { rotacion_ok = true },
	-- errores de log.addError que hacen fallar la prueba: solo los que valen siempre, sin importar
	-- el clima. true: todos los de la categoría; lista: solo los mensajes que contienen alguno.
	-- El resto (too high, too low, not increasing enough, not changing, out of range) sigue
	-- llegando como alerta pero no hace volver atrás.
	CRITICOS      = {
		sensors     = true, -- el sensor no arranca
		rotation    = true, -- el motor o sus sensores de fin de carrera no responden
		temperature = {     -- la resistencia no hace lo que corresponde a la lectura (incubator.lua)
			"temperature > max_temp and resistor is on",
			"temperature < M.min_temp and resistor is off",
		},
	},

	copia         = nil,          -- copia que está corriendo
	modo          = nil,          -- "normal" | "prueba"
	estado        = nil,          -- contenido de boot.json
	transcurrido  = 0,            -- s de prueba
	sin_hardware  = false,        -- prueba pedida para una placa sin sensores o con uno roto
}

local function ruta(nombre)
	return M.dir .. nombre
end

local function existe(nombre)
	return file.exists(ruta(nombre))
end

local function leer_json(nombre)
	local f = io.open(ruta(nombre), "r")
	if not f then
		return nil
	end
	local partes = {}
	while true do
		local c = f:read(256)
		if not c then break end
		partes[#partes + 1] = c
	end
	f:close()
	local ok, t = pcall(sjson.decode, table.concat(partes))
	if ok and type(t) == "table" then
		return t
	end
	return nil
end

local function escribir(nombre, contenido)
	local f = io.open(ruta(nombre), "w")
	if not f then
		return false
	end
	f:write(contenido)
	f:close()
	return true
end

local function copiar(origen, destino)
	local fi = io.open(ruta(origen), "rb")
	if not fi then
		return false
	end
	local fo = io.open(ruta(destino), "wb")
	if not fo then
		fi:close()
		return false
	end
	while true do
		local c = fi:read(512)
		if not c then break end
		fo:write(c)
	end
	fi:close()
	fo:close()
	return true
end

function M.otra(copia)
	return copia == "A" and "B" or "A"
end

function M.version(copia)
	return leer_json(copia .. "/version.json") or {}
end

-------------------------------------------------------------------------------------
-- Estado. Se escribe en boot.json.tmp y después se renombra: si se corta la luz en el
-- medio, leer_estado usa el .tmp.
-------------------------------------------------------------------------------------
function M.leer_estado()
	local e = leer_json(M.ESTADO) or leer_json(M.ESTADO .. ".tmp") or {}
	if e.activo ~= "A" and e.activo ~= "B" then
		e.activo = "A"
	end
	return e
end

function M.guardar_estado(e)
	local tmp = M.ESTADO .. ".tmp"
	if not escribir(tmp, sjson.encode(e)) then
		return false
	end
	file.remove(ruta(M.ESTADO))
	return file.rename(ruta(tmp), ruta(M.ESTADO))
end

-------------------------------------------------------------------------------------
-- config.json se comparte entre copias. Antes de probar otra copia se guarda una copia
-- (config.json.A o .B) para restaurarla si se vuelve atrás, porque la copia nueva pudo
-- haber migrado el archivo a un formato que la anterior no entiende.
-------------------------------------------------------------------------------------
function M.guardar_config(copia)
	return copiar(M.CONFIG, M.CONFIG .. "." .. copia)
end

-- Datos del usuario que se cargaron después de tomar la copia (fechas y estadísticas de las
-- bandejas): no son configuración que la copia nueva pueda haber migrado, así que al volver
-- atrás se conservan los valores actuales en lugar de los de la copia.
M.CONSERVAR = { "^tray_" }

local function conservar(clave)
	for _, patron in ipairs(M.CONSERVAR) do
		if string.find(clave, patron) then
			return true
		end
	end
	return false
end

function M.restaurar_config(copia)
	local respaldo = M.CONFIG .. "." .. copia
	if not existe(respaldo) then
		return false
	end
	local anterior = leer_json(respaldo)
	local actual = leer_json(M.CONFIG)
	if not (anterior and actual) then
		return copiar(respaldo, M.CONFIG) -- alguno no se puede leer: se restaura tal cual
	end
	for clave, valor in pairs(actual) do
		if conservar(clave) then
			anterior[clave] = valor
		end
	end
	-- .tmp y renombrar, para no dejar config.json a medio escribir si se corta la luz
	local tmp = M.CONFIG .. ".tmp"
	if not escribir(tmp, sjson.encode(anterior)) then
		return false
	end
	file.remove(ruta(M.CONFIG))
	return file.rename(ruta(tmp), ruta(M.CONFIG))
end

-------------------------------------------------------------------------------------
-- @function decidir	elige qué copia arrancar y en qué modo
-- La marca de prueba se borra ANTES de correr la copia nueva: cualquier reinicio antes
-- del checkpoint (error, watchdog, corte de luz, guardián) vuelve a la copia activa.
-------------------------------------------------------------------------------------
function M.decidir(e)
	if e.prueba then
		e.probando, e.prueba, e.motivo = e.prueba, nil, nil
		-- vale solo para esta prueba: se borra de boot.json para que no alcance a la siguiente
		M.sin_hardware, e.sin_hardware = e.sin_hardware == true, nil
		M.guardar_estado(e)
		return e.probando, "prueba"
	end
	if e.probando then
		M.restaurar_config(e.activo)
		e.ultimo = "rollback"
		e.motivo = e.motivo or "reinicio_en_prueba"
		e.rechazada = M.version(e.probando).version
		e.probando = nil
		M.guardar_estado(e)
	end
	return e.activo, "normal"
end

-------------------------------------------------------------------------------------
-- @function preparar	hace que require y dofile busquen primero en la copia elegida y
-- después en la raíz (credentials.lua es propio de cada placa y vive en la raíz)
-------------------------------------------------------------------------------------
function M.preparar(copia)
	package.path = ruta(copia .. "/?.lua;") .. ruta("?.lua")
	M.dofile_original = M.dofile_original or dofile
	local original = M.dofile_original
	dofile = function(nombre)
		if nombre and existe(copia .. "/" .. nombre) then
			return original(ruta(copia .. "/" .. nombre))
		end
		return original(ruta(nombre))
	end
end

-------------------------------------------------------------------------------------
-- Guardián de la prueba
-------------------------------------------------------------------------------------
function M.fallar(motivo)
	if M.fallado then
		return
	end
	M.fallado = true
	if M.guardian then
		M.guardian:unregister()
	end
	print("[ARRANQUE] la prueba de la copia " .. tostring(M.copia) .. " falló: " .. motivo)
	M.estado.motivo = motivo
	M.guardar_estado(M.estado)
	node.restart()
end

function M.critico(tipo, mensaje)
	local criterio = M.CRITICOS[tipo]
	if M.sin_hardware or not criterio then
		return false
	end
	if criterio == true then
		return true
	end
	for _, patron in ipairs(criterio) do
		if string.find(tostring(mensaje), patron, 1, true) then
			return true
		end
	end
	return false
end

-- la rotación se exige solo si el usuario no la desactivó; se lee del archivo y no del
-- firmware en prueba, para que un error en ese firmware no pueda saltearse el hito
function M.hitos_requeridos()
	local cfg = leer_json(M.CONFIG) or {}
	local requeridos = {}
	for _, h in ipairs(M.HITOS) do
		if not (h == "rotacion_ok" and cfg.rotation_enabled == false)
			and not (M.sin_hardware and M.HITOS_HARDWARE[h]) then
			requeridos[#requeridos + 1] = h
		end
	end
	return requeridos
end

function M.confirmar()
	local e = M.estado
	e.activo, e.probando, e.ultimo, e.motivo, e.rechazada = M.copia, nil, "ok", nil, nil
	M.modo = "normal"
	M.guardar_estado(e)
	print("[ARRANQUE] copia " .. M.copia .. " confirmada")
end

function M.vigilar(log)
	if not (log and log.on_error and log.milestones) then
		return M.fallar("sin_log")
	end
	-- errores registrados mientras cargaba el firmware, antes de poder suscribirse
	for tipo, mensajes in pairs(log.errors or {}) do
		for _, m in ipairs(mensajes) do
			if M.critico(tipo, m) then
				return M.fallar(tipo .. ": " .. tostring(m))
			end
		end
	end
	log.on_error(function(tipo, mensaje)
		if M.critico(tipo, mensaje) then
			M.fallar(tipo .. ": " .. tostring(mensaje))
		end
	end)

	local requeridos = M.hitos_requeridos()
	M.transcurrido = 0
	M.guardian = tmr.create()
	M.guardian:register(M.PERIODO * 1000, tmr.ALARM_AUTO, function()
		M.transcurrido = M.transcurrido + M.PERIODO
		local faltan = {}
		for _, h in ipairs(requeridos) do
			if not log.milestones[h] then
				faltan[#faltan + 1] = h
			end
		end
		if #faltan == 0 and M.transcurrido >= M.TIEMPO_MINIMO then
			M.guardian:unregister()
			M.confirmar()
		elseif M.transcurrido >= M.TIEMPO_MAXIMO then
			M.fallar("timeout: faltan " .. table.concat(faltan, ","))
		end
	end)
	M.guardian:start()
end

-------------------------------------------------------------------------------------
-- @function volver	vuelta atrás manual (la usa ota.lua); funciona durante la prueba y
-- después de confirmada. Devuelve false si la otra copia no tiene firmware.
-------------------------------------------------------------------------------------
function M.volver(motivo)
	local e = M.estado
	local anterior = M.otra(M.copia)
	if not existe(anterior .. "/" .. M.MAIN) then
		return false
	end
	e.rechazada = M.version(M.copia).version
	e.activo, e.prueba, e.probando = anterior, nil, nil
	e.ultimo, e.motivo = "rollback", motivo or "manual"
	M.restaurar_config(anterior)
	M.guardar_estado(e)
	node.restart()
	return true
end

-------------------------------------------------------------------------------------
-- @function iniciar	punto de entrada; lo llama init.lua
-------------------------------------------------------------------------------------
function M.iniciar()
	-- se cortó la luz entre borrar config.json y renombrar el .tmp (restaurar_config)
	if not existe(M.CONFIG) and existe(M.CONFIG .. ".tmp") then
		file.rename(ruta(M.CONFIG .. ".tmp"), ruta(M.CONFIG))
	end
	M.estado = M.leer_estado()
	local copia, modo = M.decidir(M.estado)
	M.copia, M.modo = copia, modo

	if not existe(copia .. "/" .. M.MAIN) then
		if modo == "prueba" then
			return M.fallar("sin_main")
		end
		local otra = M.otra(copia)
		if not existe(otra .. "/" .. M.MAIN) then
			print("[ARRANQUE] no hay firmware en A/ ni en B/")
			return false
		end
		print("[ARRANQUE] la copia " .. copia .. " no tiene " .. M.MAIN .. ", arranca " .. otra)
		copia = otra
		M.copia = otra
	end

	M.preparar(copia)
	print("[ARRANQUE] copia " .. copia .. " (" .. tostring(M.version(copia).version) .. "), modo " .. modo)
	local ok, err = pcall(dofile, M.MAIN)
	if not ok then
		print("[ARRANQUE] error al cargar: " .. tostring(err))
		if modo == "prueba" then
			M.fallar("error_carga: " .. tostring(err))
		end
		return false
	end
	if modo == "prueba" then
		M.vigilar(package.loaded.log)
	end
	return true
end

return M
