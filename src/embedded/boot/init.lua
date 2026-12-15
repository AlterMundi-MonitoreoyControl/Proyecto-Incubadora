-- SPDX-FileCopyrightText: 2026 info@altermundi.net
--
-- SPDX-License-Identifier: AGPL-3.0-only

-- Arranque estable: se instala por cable y no se actualiza a distancia.
-- Elige la copia del firmware (A/ o B/) y la prueba de forma segura: ver arranque.lua.
-- Ahorro de RAM: no guardar los nombres de variables locales (los errores siguen mostrando la
-- línea). Solo afecta a lo que se carga después, por eso va antes que todo.
if node.stripdebug then node.stripdebug(2) end

package.path = "?.lua"

-- Pines en estado seguro antes de correr cualquier copia: así no depende de que el firmware
-- (que puede ser el que se está probando) lo haga. credentials.lua está en la raíz.
local ok, err = pcall(dofile, "credentials.lua")
if not ok then
	print("[ARRANQUE] credentials.lua: " .. tostring(err))
end

ok, err = pcall(function()
	require("arranque").iniciar()
end)
if not ok then
	print("[ARRANQUE] " .. tostring(err))
	local arranque = package.loaded.arranque
	if type(arranque) == "table" and arranque.modo == "prueba" then
		node.restart() -- la marca de prueba ya se borró: vuelve a la copia anterior
	end
end
