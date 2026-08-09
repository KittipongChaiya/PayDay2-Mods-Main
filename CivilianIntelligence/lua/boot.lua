-- Civilian Intelligence :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, which is where the heist lifecycle hooks belong:
-- GroupAIStateBase exists by the time this runs, so the mod can be told when a
-- simulation starts and ends -- which is when the per-heist generator is seeded and
-- when every civilian's memory is released.
--
-- The civilian logic hooks are NOT installed here. Those classes only exist once
-- lib/units/civilians/civilianbrain has been required, so they are installed from
-- attach_civilian.lua instead.
--
-- Note what is not here: there is no GameSetup:update hook. The mod is entirely
-- event-driven, riding vanilla's own alert and detection boundaries, so it has
-- nothing to do on a frame where no civilian perceived anything.

dofile(ModPath .. "lua/init.lua")

local CI = _G.CivilianIntelligence
if CI and CI.hooks then
	CI.hooks.install_lifecycle(_G)
end
