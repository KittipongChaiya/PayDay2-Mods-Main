-- Enhanced Police AI :: hook installation point
--
-- Hooked onto lib/managers/group_ai_states/groupaistatebesiege, which is the one
-- moment the mod can be certain the class it needs to hook actually exists. Doing
-- this from the gameplay entry point instead would race the engine's own load
-- order and silently install nothing on some builds.
--
-- install() is idempotent, so it does not matter that boot.lua also tries.

dofile(ModPath .. "lua/init.lua")

if EnhancedPoliceAI and EnhancedPoliceAI.hooks then
	EnhancedPoliceAI.hooks.install(_G)
end
