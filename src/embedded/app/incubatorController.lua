-- SPDX-FileCopyrightText: 2025 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

---@diagnostic disable: lowercase-global

-----------------------------------------------------------------------------
--  This is the reference implementation to train lua fucntions. It
--  implements part of the core functionality and has some incomplete comments.
--
--  javier jorge
--
--  License:
-----------------------------------------------------------------------------
require("credentials")
require("SendToGrafana")
incubator = require("incubator")
apiserver = require("restapi")
deque = require ('deque')
log = require ('log')
configurator = require('configurator')

--log.level = "debug"
--log.usecolor=false


--holds the last 10 values
local last_temps_queue = deque.new()

controlervars = {
    rotation_enabled=true,
    rotation_activated = false,
    downtime = 0,
    uptime = 0,
    demora = 0,
    half = 0
}
-----------------------------------------------------------------------------------
-- ! @function is_temp_changing 	     verifies if temperature is changing
-- ! @param temperature						 actual temperature
------------------------------------------------------------------------------------
function is_temp_changing(temperature)
    last_temps_queue:push_right(temperature)
    if last_temps_queue:length() < 10 then
        ---les than 9 elements in the queue
        return true
    end
    if last_temps_queue:length() > 10 then
        -- remove one item
        last_temps_queue:pop_left()
    end
    local vant = nil

    for i, v in ipairs(last_temps_queue:contents()) do
        log.trace("[T] val:", i, v, vant)
        if vant ~= nil and vant ~= v then
            --everything is fine...
            return true
        end
        vant = v
    end
    --temp is not changing
    return false
end

-----------------------------------------------------------------------------------
-- ! @function temp_control 	     handles temperature control
-- ! @param temperature						 overall temperature
-- ! @param min_temp 							 temperature at which the resistor turns on
-- ! @param,max_temp 							 temperature at which the resistor turns off
------------------------------------------------------------------------------------

temp_history = {15, 15, 15}
resistor_on_counter = 0
resistor_on_temp = 0
resistor_on_derivative = 0  -- Store first derivative when heater was turned ON
low_derivative_count = 0


function temp_control(temperature, min_temp, max_temp)

    if temperature > max_temp + 4 then
        log.addError("temperature", "[T] temperature too high: " .. temperature)
    elseif temperature < min_temp - 10 then
        log.addError("temperature", "[T] temperature too low: " .. temperature)   
    end

    -- Smooth temperature
    temp_history[1] = temp_history[2]
    temp_history[2] = temp_history[3]
    temp_history[3] = temperature

    smooth_temp = ( temp_history[1]+ temp_history[2]+ temp_history[3]) / 3

    log.trace("[T] temp " .. temperature .. " min:" .. min_temp .. " max:" .. max_temp ..
              " count " .. resistor_on_counter .. " resistor on temp " .. resistor_on_temp..
                " smooth temp " .. smooth_temp)

    if resistor_on_counter == 13 then
        resistor_on_temp = smooth_temp  -- Store temperature after heater was turned ON
    end

    -- Check if the temperature is increasing effectively
    local tolerance = 0.5
    if resistor_on_counter == 200 then ---aprox 10 min
        if resistor_on_temp +tolerance  <  smooth_temp then
            log.trace("[T] temperature is increasing properly !!!!!")
            log.milestone("temperatura_ok")
            low_derivative_count = 0  -- Reset the counter if temperature is increasing
        else
            log.warn("[T] temperature too low: " .. smooth_temp)
            log.warn("[T] temperature is not increasing enough.. derivative: " ..
            resistor_on_temp +tolerance.."  <  "..smooth_temp )

            if temperature < min_temp - 4 then
                log.addError("temperature", "[T] temperature too low: " .. temperature)
            end
            log.addError("temperature", "[T] temperature is not increasing enough..: " ..
            resistor_on_temp +tolerance.."  <  "..smooth_temp )
            
        end
        resistor_on_counter = 14 --if resistor is "on" it wont be 0 next time ref temp is kept.
    end



    if incubator.resistor then
        resistor_on_counter=resistor_on_counter+1
    else
        resistor_on_counter=0
    end

    if temperature <= min_temp then
        if is_temp_changing(temperature) then
            log.trace("[T] temperature is changing")
            log.trace("[T] turn resistor on")
            incubator.heater(true)
        else
            log.addError("temperature","[T] temperature is not changing")
            log.trace("[T] turn resistor off")
            incubator.heater(false)
        end
    elseif temperature >= max_temp then
        incubator.heater(false)
        log.trace("[T] turn resistor off")
    else
        log.milestone("temperatura_ok")
    end -- end if
end     -- end function


    function get_days_since_start(start_date_ms)
        if start_date_ms == 0 then return 0 end
        
        -- Current time in milliseconds
        local current_time_ms = time.get() * 1000  -- Convert seconds to milliseconds
        
        -- Calculate elapsed time in days
        local ms_per_day = 24 * 60 * 60 * 1000
        local days_passed = math.floor((current_time_ms - start_date_ms) / ms_per_day)
        
        return days_passed
    end
    
    function should_increase_humidity()
        local tray_one_days = get_days_since_start(incubator.tray_one_date)
        local tray_two_days = get_days_since_start(incubator.tray_two_date)
        local tray_three_days = get_days_since_start(incubator.tray_three_date)
        
        -- Check if any tray is between day 18 and 21
        local function is_in_high_humidity_period(days)
            return days >= incubator.incubation_period and days <= 21
        end
        
        log.trace(string.format("Days since start - Tray1: %d, Tray2: %d, Tray3: %d", 
            tray_one_days, tray_two_days, tray_three_days))
            
        return is_in_high_humidity_period(tray_one_days) or
               is_in_high_humidity_period(tray_two_days) or
               is_in_high_humidity_period(tray_three_days)
    end
    
    function get_adjusted_humidity_limits(base_min_hum, base_max_hum)
        if should_increase_humidity() then
            return base_min_hum + 10, base_max_hum + 10
        end
        return base_min_hum, base_max_hum
    end
    
        

hum_off_counter=0
hum_on_hum=0

function hum_control(hum, min, max)
    log.trace("[H] Humidity " .. hum .. " min:" .. min .. " max:" .. max .. " humidifier " .. tostring(incubator.humidifier) .. " count "  .. hum_off_counter.. " hum old ".. hum_on_hum)

    min, max = get_adjusted_humidity_limits(min, max)

    log.trace("[H] Humidity " .. hum .. " min:" .. min .. " max:" .. max .. " humidifier " .. tostring(incubator.humidifier) .. " count "  .. hum_off_counter.. " hum old ".. hum_on_hum)
    if hum_off_counter == 0 then
        hum_on_hum = hum
    end
    if (hum > max + 20) then
        log.addError("humidity","[H] Humidity to hight" .. hum .. " min:" .. min .. " max:" .. max .. " humidifier " .. tostring(incubator.humidifier) .. " count "  .. hum_off_counter.. " hum old ".. hum_on_hum)
    end
    --if humidity is not increasing after 40 cycles, send an alert
    if hum_off_counter == 3 then
        if hum > hum_on_hum+0.5 then
            log.trace("[H] humidity is increasing")
        else
            log.addError("humidity","[H] humidity is not increasing actual:".. hum .. " min:" .. min .. " max:" .. max  .. " count: "  .. hum_off_counter.. " hum old: ".. hum_on_hum)
        end
        resistor_on_counter=0
    end

    if incubator.humidifier and incubator.humidifier_enabled then
        hum_off_counter=hum_off_counter+1
    else
        hum_off_counter=0
    end

    if hum <= min then
        local error_msg = "[H] Humidity too low: " .. hum .. " min:" .. min .. " max:" .. max .. " humidifier " .. tostring(incubator.humidifier)
        -- Add temperature blocking info if applicable
        if incubator.temperature < incubator.humidifier_min_temp then
            error_msg = error_msg .. " - BLOCKED: temp " .. incubator.temperature .. "°C < " .. incubator.humidifier_min_temp .. "°C target"
        end
        log.addError("humidity", error_msg)
        log.trace("[H] turn hum on")
        incubator.humidifier_switch(true)
    elseif hum >= max then
        log.trace("[H] turn hum off")
        incubator.humidifier_switch(false)
    else
        log.trace("[H] volver a llamar")
        incubator.humidifier_switch(incubator.humidifier)
    end -- end if
end     -- end functiofn

function read_and_control()
    temp, hum, pres = incubator.get_values()
    log.trace("[C]  t:" .. temp .. " h:" .. hum .. " p:" .. pres)
    hum_control(hum, incubator.min_hum, incubator.max_hum)
    temp_control(temp, incubator.min_temp, incubator.max_temp)
end -- end function

------------------------------------------------------------------------------------
-- ! @function read_and_send_data           is in charge of calling the read and  data sending
-- !                                        functions
------------------------------------------------------------------------------------
function read_and_send_data()
    temp, hum, pres = incubator.get_values()
    send_data_grafana(incubator.temperature, incubator.humidity, incubator.pressure, incubator.hash)
end -- read_and_send_data end

------------------------------------------------------------------------------------
-- ! @function stop_rot                     is responsible for turning off the rotation
------------------------------------------------------------------------------------
function stop_rot()
    incubator.rotation_switch(false)
    if incubator.rotation_activated == true then
        log.trace("[R] rotation working :)")
        log.milestone("rotacion_ok")
    else
        log.addError("rotation","[R] rotation error ----- sensors not activated after rotation")
        incubator.rotation_enabled = false
        --send_alert_to_grafana
    end
end

------------------------------------------------------------------------------------
-- ! @function trigger                    is responsible for checking the proper functioning of the rotation
--! @param pin                            number of pin to watch
------------------------------------------------------------------------------------

-- Debounce timers for reed switch GPIO interrupts (one per pin)
local debounce_timers = {}

function trigger_rotation_off(pin, level)
    if (level == 0) then
        -- Disable interrupt immediately to prevent re-entrant calls during bounce
        gpio.trig(pin, gpio.INTR_DISABLE)

        -- Cancel any pending debounce for this pin
        if debounce_timers[pin] then
            debounce_timers[pin]:unregister()
        else
            debounce_timers[pin] = tmr.create()
        end

        -- Wait 50ms, then confirm the signal is still low before acting
        debounce_timers[pin]:register(50, tmr.ALARM_SINGLE, function()
            if gpio.read(pin) == 1 then
                log.trace("[R] ruidoooo (debounce rejected bounce on pin ", pin, ")")
                -- Signal bounced back — re-arm interrupt and ignore
                gpio.trig(pin, gpio.INTR_DOWN, trigger_rotation_off)
                return
            end

            incubator.rotation_activated = true
            log.trace("[R]  rotation working pin activated ", pin, level)
            incubator.rotation_switch(false)

            if pin == GPIOREEDS_UP then
                log.trace("[R]  GPIOREEDS_UP ", pin, level)

                --estoy arriba
                if controlervars.demora > 0 then
                    controlervars.uptime = node.uptime() / 1000000 - controlervars.demora
                    log.trace("GPIOREEDS_UP controlled vars------------", controlervars.downtime, " ",
                        controlervars.uptime, " ", controlervars.demora)
                else
                    log.trace("GPIOREEDS_UP controlled vars------------", controlervars.demora)
                end
            elseif pin == GPIOREEDS_DOWN then
                log.trace("[R]  GPIOREEDS_DOWN ", pin, level)
                if controlervars.demora > 0 then
                    controlervars.downtime = node.uptime() / 1000000 - controlervars.demora
                    log.trace("GPIOREEDS_DOWN controled vars------------", controlervars.downtime, " ",
                        controlervars.uptime, " ", controlervars.demora)
                else
                    log.trace("GPIOREEDS_DOWN controlled vars------------", controlervars.demora)
                end
            else
                controlervars.rotation_enabled = false
                log.addError("rotation","[R] rotation disabled, sensors are not working")
            end
        end)
        debounce_timers[pin]:start()
    end
end

------------------------------------------------------------------------------------
-- ! @function enable rotation will be trigered when a switch is deactivated
------------------------------------------------------------------------------------
function enable_rotation(pin, level)
    if (level == 1) then
        -- Disable interrupt immediately to prevent re-entrant calls during bounce
        gpio.trig(pin, gpio.INTR_DISABLE)

        -- Cancel any pending debounce for this pin
        if debounce_timers[pin] then
            debounce_timers[pin]:unregister()
        else
            debounce_timers[pin] = tmr.create()
        end

        -- Wait 50ms, then confirm the signal is still high before acting
        debounce_timers[pin]:register(50, tmr.ALARM_SINGLE, function()
            if gpio.read(pin) == 0 then
                log.trace("[R] noise, not able to enable rotation (debounce rejected bounce on pin ", pin, ")")
                -- Signal bounced back — re-arm interrupt and ignore
                gpio.trig(pin, gpio.INTR_UP, enable_rotation)
                return
            end
            log.trace("[R] rotation working rotation is active thanks to pin ", pin, " level ", level)
            incubator.rotation_enabled = true
        end)
        debounce_timers[pin]:start()
    end
end

function abortrotation_and_notify()
    if incubator.rotation_enabled then
        return
    else
        log.addError("rotation","[R] Fatalllllllllll rotation not working pin not de activated pin DOWN ",
        gpio.read(GPIOREEDS_DOWN), ",UP ", gpio.read(GPIOREEDS_UP))
        incubator.rotation_switch(false)
    end
end

------------------------------------------------------------------------------------
-- ! @function rotate                     is responsible for starting the rotation
------------------------------------------------------------------------------------
function rotate()
    log.trace("[R] rotation-------------------------------")
    if not incubator.rotation_configured then
        log.trace("[R] rotation disabled by config")
        return
    end
    if incubator.rotation_enabled then
        --will be activated when switch goes down
        incubator.rotation_activated = false

        
        gpio.trig(GPIOREEDS_DOWN, gpio.INTR_DISABLE)
        gpio.trig(GPIOREEDS_UP, gpio.INTR_DISABLE)
        -- only subscribe to the interrupts if state is up
        -- Check if both pins are in the "up" state (assuming 1 is "up")
        if gpio.read(GPIOREEDS_UP) == 1 then
            -- Subscribe to interrupts, it will go down when sensor is activated
            gpio.trig(GPIOREEDS_UP, gpio.INTR_DOWN, trigger_rotation_off)
        else
            --if switch is down it shuld quickly go up ... if not disable rotation and notify
            incubator.rotation_enabled = false
            gpio.trig(GPIOREEDS_UP, gpio.INTR_UP, enable_rotation)
        end

        if gpio.read(GPIOREEDS_DOWN) == 1 then
            gpio.trig(GPIOREEDS_DOWN, gpio.INTR_DOWN, trigger_rotation_off)
        else
            --if switch is down it shuld quickly go up ... if not disable rotation and notify
            incubator.rotation_enabled = false
            gpio.trig(GPIOREEDS_DOWN, gpio.INTR_UP, enable_rotation)
        end
        if gpio.read(GPIOREEDS_DOWN) == 0 or gpio.read(GPIOREEDS_UP) == 0 then
          

        --this timers are registered only once, so any change will be reflected after reset
            abortrotation:register(incubator.rotation_switch_deactivate_time, tmr.ALARM_SINGLE, abortrotation_and_notify) 
            abortrotation:start()
        end


        incubator.rotation_switch(true)
        log.trace("[R] turn rotation on-------------------------------")
        stoprotation:register(incubator.rotation_duration, tmr.ALARM_SINGLE, stop_rot)

        -- wait a reasonable ammount of time, but just in case, if everything fails, stop rotation
        stoprotation:start()
    else
        log.addError("rotation","[R] rotation disabled, sensors are not working")
    end
end



------------------------------------------------------------------------------------
-- ! @function incubator.init_values           start incubator values
-- ! @function incubator.init_module           start the incubator modules
-- ! @function incubator.init_testing          set test mode

-- ! @param incubator
------------------------------------------------------------------------------------

incubator.init_values()
configurator.init_module(incubator)

------------------------------------------------------------------------------------
-- ! timers
------------------------------------------------------------------------------------

rotate_half_timer = tmr.create()
stoprotation = tmr.create()
abortrotation = tmr.create()

send_data_timer = tmr.create()
send_data_timer:register(10000, tmr.ALARM_AUTO, read_and_send_data)
-- send_data_timer:start()

temp_control_timer = tmr.create()
temp_control_timer:register(3000, tmr.ALARM_AUTO, read_and_control)
-- temp_control_timer:start()

rotation = tmr.create()
rotation:register(incubator.rotation_period, tmr.ALARM_AUTO, rotate)
-- rotation:start()

-- local send_heap_uptime = tmr.create()
-- send_heap_uptime:register(30000, tmr.ALARM_AUTO, send_heap_and_uptime_grafana)
-- send_heap_uptime:start()

--timer que rota dos veces y luego hasta la mitad
function rotateandgettimes()
    -- el timer sigue vivo: si el usuario vuelve a habilitar la rotación, la calibración continúa
    if not incubator.rotation_configured then
        return
    end
    controlervars.demora = node.uptime() / 1000000
    if (controlervars.downtime > 0 and controlervars.uptime == 0) then
        log.trace("[R] ----------primero downtime  ", controlervars.downtime)
        if math.floor(controlervars.downtime / 2) > 1 then
            controlervars.half = math.floor(controlervars.downtime / 2) * 1000
        else
            controlervars.half = 3 * 1000
        end
    elseif (controlervars.downtime == 0 and controlervars.uptime > 0) then
        log.trace("[R] ------------primero uptime  ", controlervars.uptime)
        if math.floor(controlervars.uptime / 2) > 1 then
            controlervars.half = math.floor(controlervars.uptime / 2) * 1000
        else
            controlervars.half = 3 * 1000
        end
    end
    if (controlervars.downtime > 0 and controlervars.uptime > 0) then
        rotateandgettimes_timer:unregister()
        incubator.rotation_duration = math.floor(math.max(controlervars.downtime,controlervars.uptime)*1000 + 3000)
        log.trace("[R] Setting rotation duration to    ",  incubator.rotation_duration )
        rotate_half_timer:register(controlervars.half, tmr.ALARM_SINGLE, function()
            incubator.rotation_switch(false)
            log.trace("[R] Finished rotating half for ...   ", controlervars.half)
            log.trace("[R] Rotation is working ... starting with the rest ", controlervars.half)
            rotation:start()
        end)
        incubator.rotation_switch(true)
        log.trace("[R] rotating half for ...   ", controlervars.half)
        rotate_half_timer:start()
    else
        log.trace("[R] turn rotation on again ------------", controlervars.downtime, " ", controlervars.uptime, " ",
            controlervars.demora)
        rotate()
    end
end


if gpio.read(GPIOREEDS_UP) == 1 and gpio.read(GPIOREEDS_DOWN) == 1 then
    --encontrar un sensor
    log.trace("[R] turn rotation on first time ")
    rotate()
else
    log.trace("[R] at least one sensor is active not activating rotation")
end
--medir tiempos y dejar en la mitad
-- Start essential services regardless of rotation status
temp_control_timer:start()
send_data_timer:start()
log.trace("[INIT] Essential services (temperature/humidity control and data sending) started")

-- Initialize rotation if sensors are working
rotateandgettimes_timer = tmr.create()
rotateandgettimes_timer:register(incubator.rotation_duration+5000, tmr.ALARM_AUTO, rotateandgettimes)
rotateandgettimes_timer:start()






apiserver.init_module(incubator, configurator)
log.milestone("api_ok")
incubator.enable_testing(false)

------------------------------------------------------------------------------------
-- ! timers
------------------------------------------------------------------------------------


-- stoprotation = tmr.create()
-- abortrotation = tmr.create()

-- send_data_timer = tmr.create()
-- send_data_timer:register(10000, tmr.ALARM_AUTO, read_and_send_data)
-- -- send_data_timer:start()

-- temp_control_timer = tmr.create()
-- temp_control_timer:register(3000, tmr.ALARM_AUTO, read_and_control)
-- -- temp_control_timer:start()

-- rotation = tmr.create()
-- rotation:register(incubator.rotation_period, tmr.ALARM_AUTO, rotate)
-- -- rotation:start()

-- -- local send_heap_uptime = tmr.create()
-- -- send_heap_uptime:register(30000, tmr.ALARM_AUTO, send_heap_and_uptime_grafana)
-- -- send_heap_uptime:start()
