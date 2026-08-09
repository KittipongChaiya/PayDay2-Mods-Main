-- Enhanced Team AI (loud) :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, so the GameSetup class exists by the time
-- this runs. We ensure the mod is loaded, then post-hook GameSetup:update --
-- which the engine calls every frame during a heist and nowhere else -- to drive
-- the controller tick.
--
-- This is the mod's ONLY per-frame cost. The controller does its own gating: on
-- a frame with nothing due it returns after a single number comparison, and
-- during stealth it returns after two.
--
-- Note what does not happen here: no engine function is patched. The tactics
-- adapters register their seams at load and are installed by patch/apply.lua on
-- the first alarm, so a stealth-only heist leaves the engine untouched.

dofile(ModPath .. "lua/init.lua")

if EnhancedTeamAILoud and EnhancedTeamAILoud._loaded and not EnhancedTeamAILoud._update_hooked then
	EnhancedTeamAILoud._update_hooked = true

	-- init.lua pcalls each module, so a partial load is a state to survive.
	if EnhancedTeamAILoud.controller then EnhancedTeamAILoud.controller:attach() end
	if EnhancedTeamAILoud.interop then EnhancedTeamAILoud.interop.attach() end

	Hooks:PostHook(GameSetup, "update", "EnhancedTeamAILoud_GameSetupUpdate", function(self, t, dt)
		local ETAL = _G.EnhancedTeamAILoud
		if ETAL and ETAL.controller then
			ETAL.controller:update(t, dt)
			if ETAL.interop then ETAL.interop.heartbeat(t) end
		end
	end)

	-- A new heist is a clean slate: no plan, no budget history, no gate memory.
	Hooks:PostHook(GameSetup, "init_finalize", "EnhancedTeamAILoud_GameSetupInit", function()
		local ETAL = _G.EnhancedTeamAILoud
		if ETAL and ETAL.controller then
			ETAL.controller:reset()
			ETAL.controller:attach()
		end
	end)
end
