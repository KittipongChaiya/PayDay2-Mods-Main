-- Auto Loot Bots :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, so the GameSetup class exists by the time
-- this runs. We ensure the mod is loaded, then post-hook GameSetup:update --
-- which the engine calls every frame during a heist (and nowhere else) -- to
-- drive the controller tick. The controller does its own host/state gating.

dofile(ModPath .. "lua/init.lua")

if AutoLootBots and not AutoLootBots._update_hooked then
	AutoLootBots._update_hooked = true

	Hooks:PostHook(GameSetup, "update", "AutoLootBots_GameSetupUpdate", function(self, t, dt)
		if AutoLootBots and AutoLootBots.controller then
			AutoLootBots.controller:update(t, dt)
		end
	end)
end
