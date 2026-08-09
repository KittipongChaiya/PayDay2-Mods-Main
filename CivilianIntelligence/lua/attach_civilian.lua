-- Civilian Intelligence :: civilian AI entry point
--
-- Hooked onto lib/units/civilians/civilianbrain, which requires every CivilianLogic*
-- class at the top of its own file. That makes this the first moment at which those
-- classes are guaranteed to exist -- hooking them from gamesetup would silently
-- install nothing, because the class tables would not be there yet.
--
-- A level with no civilians never loads civilianbrain, so this never runs there.
-- That is correct: with no civilians there is nothing for the mod to do.

dofile(ModPath .. "lua/init.lua")

local CI = _G.CivilianIntelligence
if CI and CI.hooks then
	CI.hooks.install_civilian(_G)
end
