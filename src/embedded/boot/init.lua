-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-- Arranque estable: se instala por cable y no se actualiza a distancia.
-- Elige la copia del firmware (A/ o B/) y la prueba de forma segura: ver arranque.lua.
package.path = "?.lua"
local ok, err = pcall(function()
	require("arranque").iniciar()
end)
if not ok then
	print("[ARRANQUE] " .. tostring(err))
	local arranque = package.loaded.arranque
	if type(arranque) == "table" and arranque.modo == "prueba" then
		node.restart() -- la marca de prueba ya se borró: vuelve a la copia anterior
	elseif not (type(arranque) == "table" and arranque.copia) then
		pcall(dofile, "credentials.lua") -- no arrancó nada: al menos pines en estado seguro
	end
end
