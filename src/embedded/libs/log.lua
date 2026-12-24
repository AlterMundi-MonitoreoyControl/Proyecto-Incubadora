-- Copyright (c) 2016 rxi
-- SPDX-FileCopyrightText: 2025 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

local log = {
    _version = "0.1.0",
    throttle_interval=10, --in seconds, must be greater than 5 seconds
    throttle_type_interval=240,  --seconds
    _last_humidity = 240, --initial time to avoid sending humidity errors at the beginning 
    _last_temperature = 900 --initial time to avoid sending temperature errors at the beginning
}

-- Initialize the error table
log.errors = {
    temperature = {},
    humidity = {},
    rotation = {},
    wifi = {},
    sensors = {},
    ota = {}
}


-- Envíos HTTP esperando respuesta, por destino: { [dest] = node.uptime() al mandarlo }
log.http_en_curso = {}
log.http_timeout = 10000 -- ms

-- Prioridad: las alertas (ntfy) mandan con log.min_heap libre. El resto (mediciones y logs a
-- Grafana) necesita log.min_heap_baja, para dejarle a las alertas el lugar de una tarea HTTP
-- (~4 KB), y no manda nada mientras haya una alerta que no pudo salir por falta de memoria
-- (log.alertas_sin_memoria). Si la alerta salió y el servidor la rechazó (por ejemplo 429), no
-- tiene sentido frenar a Grafana.
log.min_heap = 20000
log.min_heap_baja = 24000
local PRIORITARIOS = { ntfy = true }

-- Alertas que no salieron (poca memoria, sin WiFi, límite de frecuencia o el servidor falló):
-- se reintentan de a una cada log.reintento_ms. Se guardan las últimas log.max_pendientes y cada
-- una se descarta después de log.max_intentos envíos fallidos.
log.alertas_pendientes = {}
log.alertas_sin_memoria = false
log.max_pendientes = 3
log.max_intentos = 5
log.reintento_ms = 30000

------------------------------------------------------------------------------------
-- ! @function http_post     POST asíncrono que no puede dejar a la placa sin memoria. No manda
-- !                         nada si hay poca memoria, no hay WiFi, la OTA está trabajando o el
-- !                         envío anterior a [dest] no terminó: cada envío pendiente ocupa una
-- !                         tarea y memoria, y con el servidor lento se acumulaban hasta que
-- !                         http.post fallaba ("cannot create rtos task") y Lua reiniciaba.
-- ! @param throttle         true: además respeta log.throttle_interval para [dest]
-- ! @return                 true si lo mandó; si no, false y el motivo
------------------------------------------------------------------------------------
function log.http_post(dest, url, headers, body, on_result, throttle)
    local prioritario = PRIORITARIOS[dest]
    if not prioritario and log.alertas_sin_memoria and #log.alertas_pendientes > 0 then
        return false, "alertas pendientes"
    end

    local minimo = prioritario and log.min_heap or log.min_heap_baja
    if node.heap and node.heap() < minimo then
        print(dest .. ": Low memory, skipping HTTP request.")
        return false, "memoria"
    end

    if wifi and wifi.sta and wifi.sta.status and wifi.STA_GOTIP and wifi.sta.status() ~= wifi.STA_GOTIP then
        print(dest .. ": WiFi not connected, skipping HTTP request.")
        return false, "wifi"
    end

    -- la OTA necesita la memoria para bajar y verificar
    local ota = package.loaded.ota
    if type(ota) == "table" and ota.ocupado then return false, "ota" end

    -- uno solo a la vez, de cualquier destino: cada envío es una tarea con su stack y su cliente
    -- HTTP, y varios juntos no entran en memoria. Si la respuesta nunca llegó, se da por perdido
    -- después de 2 timeouts. node.uptime() da la parte baja en µs y vuelve a 0 cada ~71 min: una
    -- resta negativa también lo da por perdido.
    local ahora = node.uptime()
    for otro, desde in pairs(log.http_en_curso) do
        local espera = ahora - desde
        if espera >= 0 and espera < log.http_timeout * 2000 then return false, "en curso" end
        log.http_en_curso[otro] = nil
    end

    if throttle and not log.throttle_check(dest, log.throttle_interval) then
        return false, "throttle"
    end

    -- Conexión armada a mano y no http.post: http.post corre request() con el manejador de errores
    -- del firmware, así que si no puede crear su tarea ("cannot create rtos task") el error no
    -- llega acá, y además deja sin liberar el cliente HTTP (~3 KB por intento fallido, ver
    -- make_oneshot_request en http.c). Con request() bajo pcall el error se ve en el momento y la
    -- conexión fallida la libera el recolector. El callback no debe nombrar a la conexión: el
    -- firmware lo guarda en el registro y la conexión no se liberaría nunca.
    collectgarbage("collect")
    local ok, err = pcall(function()
        local c = http.createConnection(url, http.POST,
            { headers = headers, timeout = log.http_timeout, async = true })
        c:setbody(body)
        c:on("complete", function(code_return)
            log.http_en_curso[dest] = nil
            if on_result then on_result(code_return) end
            collectgarbage("collect")
        end)
        log.http_en_curso[dest] = ahora
        c:request()
    end)
    if not ok then
        log.http_en_curso[dest] = nil
        print(dest .. ": HTTP request failed: " .. tostring(err))
        collectgarbage("collect")
        return false, "error" -- quien llama decide (una alerta vuelve a la cola)
    end
    return true
end

------------------------------------------------------------------------------------
-- ! @function al_error      reemplaza al manejador de errores de NodeMCU, que imprime el error y
-- !                         reinicia la placa a los 2 s. http.post llama a Lua con ese manejador,
-- !                         así que si no puede crear su tarea ("cannot create rtos task", falta
-- !                         memoria) el error no llega al pcall de http_post y reiniciaba la placa.
-- !                         log.http_post ya atrapa ese error por su cuenta; esto queda por si
-- !                         algún otro código usa http.post. Cualquier otro error reinicia como
-- !                         siempre.
------------------------------------------------------------------------------------
function log.al_error(mensaje)
    print(mensaje)
    if tostring(mensaje):find("cannot create rtos task", 1, true) then
        collectgarbage("collect")
        return
    end
    tmr.create():alarm(2000, tmr.ALARM_SINGLE, function() node.restart() end)
end
if node.setonerror then node.setonerror(log.al_error) end

function log.send_to_grafana(message)
    local alert_string = "log,device=" .. INICIALES .. " message=\"" .. message .. "\" " ..
        string.format("%.0f", ((time.get()) * 1000000000))
    local token_grafana = "token:e98697797a6a592e6c886277041e6b95"
    local url = SERVER
    local headers = {
        ["Content-Type"] = "text/plain",
        ["Authorization"] = "Basic " .. token_grafana
    }
    log.http_post("log", url, headers, alert_string, function(code_return)
        if (code_return ~= 204) then
            print("error de loggg " .. tostring(code_return))
        end
    end, true)
end

local reintento_programado = false
local encolar

-- manda una alerta {texto, intentos}; si el servidor no responde 200 vuelve a la cola
local function mandar_ntfy(alerta, throttle)
    local headers = { ["Content-Type"] = "text/plain" }
    local ok, motivo = log.http_post("ntfy", log.ntfy_url, headers, alerta.texto, function(code_return)
        if code_return == 200 then
            log.trace("Notification sent successfully")
            return
        end
        log.trace("Failed to send notification: " .. tostring(code_return))
        -- -1: no salió por falta de memoria, no cuenta como intento; solo cuentan los
        -- rechazos del servidor
        if code_return ~= -1 then alerta.intentos = alerta.intentos + 1 end
        if alerta.intentos < log.max_intentos then encolar(alerta) end
    end, throttle)
    if ok then
        log.alertas_sin_memoria = false
    elseif motivo == "memoria" or motivo == "error" then
        log.alertas_sin_memoria = true
    end
    return ok
end

-- reintenta la alerta más vieja; mientras queden, vuelve a programarse (timer SINGLE rearmado)
function log.reintentar_alertas()
    local alerta = log.alertas_pendientes[1]
    if alerta and mandar_ntfy(alerta, false) then
        table.remove(log.alertas_pendientes, 1)
    end
end

local function programar_reintento()
    if reintento_programado or not tmr then return end
    reintento_programado = true
    tmr.create():alarm(log.reintento_ms, tmr.ALARM_SINGLE, function()
        reintento_programado = false
        log.reintentar_alertas()
        if #log.alertas_pendientes > 0 then programar_reintento() end
    end)
end

encolar = function(alerta)
    table.insert(log.alertas_pendientes, alerta)
    if #log.alertas_pendientes > log.max_pendientes then
        table.remove(log.alertas_pendientes, 1) -- se descarta la más vieja
    end
    programar_reintento()
end

function log.send_to_ntfy(alert)
    if not log.ntfy_enabled or not log.ntfy_url then
        print("NTFY not enabled or URL not set")
        return
    end
    local alerta = { texto = alert, intentos = 0 }
    -- con alertas en cola, esta espera su turno detrás de ellas
    if #log.alertas_pendientes > 0 or not mandar_ntfy(alerta, true) then
        encolar(alerta)
    end
end

function log.throttle_check(key,throttle_time)
    -- Throttle: prevent sending too frequently
    local throttle_key = "_last_" .. key
    log[throttle_key] = log[throttle_key] or 0
    
    local time_diff = time.get() - log[throttle_key]
    if time_diff > 3600 then
        log[throttle_key] = time.get() -- Reset if difference is too large
    end
    
    if time_diff < (throttle_time or 15) then
        local remaining = throttle_time - time_diff  -- Calculate remaining time correctly
        print(throttle_key .. ": Notification throttled. " .. remaining .. " seconds left")
        print(throttle_key .. ": throttle_time=" .. tostring(throttle_time) .. " time_diff=" .. tostring(time_diff).."time ".. time.get() .." ".. log[throttle_key])
        return false
    else
        print(throttle_key .. ": not throttled registering error. ")
    end
    
    log[throttle_key] = time.get() + math.random(1,5) -- use random to avoid starvation of other errors 
    return true
end

-------------------------------------------------------------------------------------
-- Suscriptores: quien necesite enterarse de cada error (por ejemplo el guardián de la
-- actualización remota) se suscribe acá. No se pierde ninguno, a diferencia de
-- log.errors que guarda solo los últimos de cada tipo.
-------------------------------------------------------------------------------------
log.error_listeners = {}
log.milestone_listeners = {}
log.milestones = {} -- hitos alcanzados desde el arranque: nombre -> node.uptime() en µs

local function notify(listeners, ...)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, ...)
        if not ok then
            print("log listener error: " .. tostring(err))
        end
    end
end

function log.on_error(fn)
    table.insert(log.error_listeners, fn)
end

function log.on_milestone(fn)
    table.insert(log.milestone_listeners, fn)
end

-------------------------------------------------------------------------------------
-- @function log.milestone	marca que el firmware llegó a un punto en que funciona bien
-- (temperatura en rango, rotación verificada, API levantada). Se notifica una sola vez.
-------------------------------------------------------------------------------------
function log.milestone(name)
    if log.milestones[name] then
        return
    end
    log.milestones[name] = node.uptime()
    print("[MILESTONE] " .. name)
    notify(log.milestone_listeners, name)
end

function log.addError(errorType, message)
    notify(log.error_listeners, errorType, message)
    -- register all errors
    if log.errors[errorType] ~= nil then
        table.insert(log.errors[errorType], message..","..string.format("%.0f", ((time.get()) * 1000000000)))
        -- Keep only the latest two messages
        if #log.errors[errorType] > 2 then
            table.remove(log.errors[errorType], 1) -- Remove the oldest message
        end
    else
        log.trace("Invalid error type: " .. errorType)
    end

    -- Use the extracted throttle method
    if not log.throttle_check(errorType, log.throttle_type_interval) then
        return
    end

    log.error(message)

end

function log.getErrors(errorType)
    return log.errors[errorType] or {}
end

function log.printAllErrors()
    for errorType, messages in pairs(log.errors) do
        print(errorType .. " errors:")
        for _, message in ipairs(messages) do
            print("  - " .. message)
        end
    end
end

log.usecolor = true
log.outfile = nil
log.grafana = true
log.level = "trace"
log.x86 = false
log.ntfy_enabled = true -- Enable sending notifications through ntfy
--hardcoded url to make sure it is unique
log.ntfy_url = "http://ntfy.sh/" .. "incu-"..string.gsub(wifi.sta.getmac(),":","")

local modes = {{
    name = "trace",
    color = "\27[34m"
}, {
    name = "debug",
    color = "\27[36m"
}, {
    name = "info",
    color = "\27[32m"
}, {
    name = "warn",
    color = "\27[33m"
}, {
    name = "error",
    color = "\27[31m"
}, {
    name = "fatal",
    color = "\27[35m"
}, {
    name = "test",
    color = "\27[30m"
}}

local function fsize(file)
    local current = file:seek() -- get current position
    local size = file:seek("end") -- get file size
    file:seek("set", current) -- restore position
    return size
end

-- function log.send_to_grafana(message)

--     local alert_string = "log,device=" .. INICIALES .. " message=\"" .. message .. "\" " ..
--                              string.format("%.0f", ((time.get()) * 1000000000))

--     local token_grafana = "token:e98697797a6a592e6c886277041e6b95"
--     local url = SERVER

--     local headers = {
--         ["Content-Type"] = "text/plain",
--         ["Authorization"] = "Basic " .. token_grafana
--     }

--    http.post(url, {
--        headers = headers
--    }, alert_string, function(code_return, data_return)
--        if (code_return ~= 204) then
--            print("error de loggg " .. code_return)
--        end
--    end) -- * post function end
-- end -- * send_data_grafana end

-- -- Function to send notification through NTFY
-- function log.send_to_ntfy(alert)
-- 	-- Check if NTFY is properly configured
-- 	if not log.ntfy_enabled or not log.ntfy_url then
-- 		print("NTFY not enabled or URL not set")
-- 		return
-- 	end

-- 	local headers = {
-- 		["Content-Type"] = "text/plain"
-- 	}

-- 	-- Send POST request to NTFY
-- 	http.post(log.ntfy_url, {
-- 		headers = headers
-- 	}, alert, function(code_return, _)
-- 		if code_return ~= 200 then
-- 			log.trace("Failed to send notification: " .. code_return)
-- 		else
-- 			log.trace("Notification sent successfully")
-- 		end
-- 	end)
-- end

local levels = {}
for i, v in ipairs(modes) do
    levels[v.name] = i
end

local round = function(x, increment)
    increment = increment or 1
    x = x / increment
    return (x > 0 and math.floor(x + .5) or math.ceil(x - .5)) * increment
end

local _tostring = tostring

local tostring = function(...)
    local t = {}
    for i = 1, select('#', ...) do
        local x = select(i, ...)
        if type(x) == "number" then
            x = round(x, .01)
        end
        t[#t + 1] = _tostring(x)
    end
    return table.concat(t, " ")
end

for i, x in ipairs(modes) do
    local nameupper = x.name:upper()
    log[x.name] = function(...)

        -- Return early if we're below the log level
        if i < levels[log.level] then
            return
        end

        local msg = tostring(...)
        local strtime = " "
        local lineinfo = " "
        if log.x86 then
            local info = debug.getinfo(2, "Sl")
            lineinfo = info.short_src .. ":" .. info.currentline
            strtime = os.date("%H:%M:%S")
        else
            lineinfo = " "
            local thismoment = time.getlocal()
            strtime = string.format("%04d-%02d-%02d %02d:%02d:%02d DST:%d", thismoment["year"], thismoment["mon"], thismoment["day"],
            thismoment["hour"], thismoment["min"], thismoment["sec"], thismoment["dst"])
        end

        -- Output to console
        print(string.format("%s[%-6s%s]%s %s: %s", log.usecolor and x.color or "", nameupper, strtime,
            log.usecolor and "\27[0m" or "", lineinfo, msg))

        -- Send error logs to NTFY if enabled (antes que Grafana: se manda de a un envío por vez
        -- y la alerta tiene prioridad)
        if log.ntfy_enabled and log.ntfy_url and nameupper == "ERROR" then
                log.send_to_ntfy(string.format("[%-6s%s] %s: %s\n",nameupper, strtime, lineinfo, msg))
		end

        -- Output to grafana
        if log.grafana and nameupper == "ERROR" then
            log.send_to_grafana(string.format("[%-6s%s] %s: %s\n", nameupper, strtime, lineinfo, msg))
        end
        -- Output to log file
        if log.outfile then
            local fp = io.open(log.outfile, "a")
            local str = string.format("[%-6s%s] %s: %s\n", nameupper, strtime, lineinfo, msg)
            fp:write(str)
            fp:close()
        end

    end
end

return log
