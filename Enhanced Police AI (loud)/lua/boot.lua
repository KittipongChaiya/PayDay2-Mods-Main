-- Enhanced Police AI :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, which the game loads once per session before
-- any heist starts. All this does is ensure the mod is initialised; the hooks
-- themselves are installed from runtime/hooks the first time the AI director is
-- known to exist, because the GroupAI classes are not loaded yet at this point.
--
-- Deliberately no GameSetup:update hook: the mod does all of its work on the
-- vanilla AI director tick and has nothing per-frame to do.

dofile(ModPath .. "lua/init.lua")

if EnhancedPoliceAI and EnhancedPoliceAI.hooks then
	EnhancedPoliceAI.hooks.install(_G)
end
