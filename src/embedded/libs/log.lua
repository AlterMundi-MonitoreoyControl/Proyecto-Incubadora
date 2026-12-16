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


-- Generalized HTTP send with preflight checks
local function safe_http_post(dest, url, headers, body, on_result)
    -- Check available heap
    if node.heap and node.heap() < (log.min_heap or 20000) then
        print(dest .. ": Low memory, skipping HTTP request.")
        return
    end

    -- Check WiFi connectivity (pseudo-code, adapt as needed)
    if wifi and wifi.sta and wifi.sta.status and wifi.STA_GOTIP and wifi.sta.status() ~= wifi.STA_GOTIP then
        print(dest .. ": WiFi not connected, skipping HTTP request.")
        return
    end

    if not log.throttle_check(dest, log.throttle_interval) then
        return
    end

    -- Actually send HTTP request
    http.post(url, { headers = headers }, body, function(code_return, data)
        if on_result then on_result(code_return, data) end
        -- Clean up
        headers = nil; body = nil; data = nil
        collectgarbage("collect")
    end)
end

function log.send_to_grafana(message)
    local alert_string = "log,device=" .. INICIALES .. " message=\"" .. message .. "\" " ..
        string.format("%.0f", ((time.get()) * 1000000000))
    local token_grafana = "token:e98697797a6a592e6c886277041e6b95"
    local url = SERVER
    local headers = {
        ["Content-Type"] = "text/plain",
        ["Authorization"] = "Basic " .. token_grafana
    }
    safe_http_post("grafana", url, headers, alert_string, function(code_return)
        if (code_return ~= 204) then
            print("error de loggg " .. tostring(code_return))
        end
    end)
end

function log.send_to_ntfy(alert)
    if not log.ntfy_enabled or not log.ntfy_url then
        print("NTFY not enabled or URL not set")
        return
    end
    local headers = { ["Content-Type"] = "text/plain" }
    safe_http_post("ntfy", log.ntfy_url, headers, alert, function(code_return)
        if code_return ~= 200 then
            log.trace("Failed to send notification: " .. tostring(code_return))
        else
            log.trace("Notification sent successfully")
        end
    end)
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

        -- Output to grafana
        if log.grafana and nameupper == "ERROR" then
            log.send_to_grafana(string.format("[%-6s%s] %s: %s\n", nameupper, strtime, lineinfo, msg))
        end

        -- Send error logs to NTFY if enabled
        if log.ntfy_enabled and log.ntfy_url and nameupper == "ERROR" then
                log.send_to_ntfy(string.format("[%-6s%s] %s: %s\n",nameupper, strtime, lineinfo, msg))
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
