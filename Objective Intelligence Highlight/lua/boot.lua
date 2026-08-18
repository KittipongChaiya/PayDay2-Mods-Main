-- Objective Intelligence Highlight :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, so the GameSetup class exists by the time
-- this runs and every class the mod hooks has been loaded.
--
-- Three lifecycle points:
--   init_finalize -- the heist is set up; install hooks and start the controller
--   update        -- one frame; the controller drains events and, only if
--                    something changed, re-evaluates
--   destroy       -- the heist is over; release every outline and marker

dofile(ModPath .. "lua/init.lua")

local OIH = _G.ObjectiveIntel

if OIH and OIH._loaded and not OIH._game_hooked then
	OIH._game_hooked = true

	Hooks:PostHook(GameSetup, "init_finalize", "OIH_GameStart", function()
		OIH.guard.call("boot.start", function()
			OIH.hooks:install()
			OIH.controller:start()
		end)
	end)

	-- The one hook that runs every frame is the one that most needs containing:
	-- an uncaught error here unwinds into GameSetup:update and takes the heist
	-- down. Guard.call reports a given site once and then stays quiet, so a
	-- persistent fault degrades to "highlights stop updating" rather than a crash
	-- or a log flood.
	Hooks:PostHook(GameSetup, "update", "OIH_GameUpdate", function()
		OIH.guard.call("boot.update", function()
			OIH.controller:update()
		end)
	end)

	Hooks:PostHook(GameSetup, "destroy", "OIH_GameEnd", function()
		OIH.guard.call("boot.stop", function()
			OIH.controller:stop()
		end)
	end)
end
