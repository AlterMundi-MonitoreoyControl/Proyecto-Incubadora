-- SPDX-FileCopyrightText: 2025 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

--Solo usar en producción 
dofile("credentials.lua")
--dofile("wifiinit.lua")
-- modo actualización: lo pide POST /ota/check en modo incubadora (ota_api.lua). Sin el pedido,
-- modo incubadora.
local a = package.loaded.arranque
if file.exists("ota_pedido.json") and a and a.modo == "prueba" then
	file.remove("ota_pedido.json")
end
if file.exists("ota_pedido.json") then
	dofile("modo_update.lua")
else
	dofile("incubatorController.lua")
end
