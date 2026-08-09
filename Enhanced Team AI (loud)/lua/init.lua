-- Enhanced Team AI (loud) :: bootstrap
--
-- Loaded (idempotently) from both hook entry points -- boot.lua (gamesetup) and
-- menu.lua (menumanager) -- so the mod is fully initialised whichever runs
-- first. Creates the single global, loads every module in dependency order,
-- then loads persisted settings.
--
-- Load order matters in one direction only: a module captures its dependencies
-- as locals at load time, so anything it names must already exist. The order
-- below is the dependency DAG flattened -- core, then the gate, then the patch
-- machinery, then world, analysis, command, tactics, and finally the controller
-- that drives them. tests/test_boundaries.lua fails the build if any file
-- reaches upward.

if _G.EnhancedTeamAILoud and _G.EnhancedTeamAILoud._loaded then
	return
end

_G.EnhancedTeamAILoud = _G.EnhancedTeamAILoud or {}
local ETAL = _G.EnhancedTeamAILoud

ETAL.VERSION = "1.1.2"
ETAL.mod_path = ETAL.mod_path or ModPath

local loaded, failed = 0, 0

local function load_module(rel)
	local ok, err = pcall(dofile, ETAL.mod_path .. "lua/" .. rel)
	if ok then
		loaded = loaded + 1
	else
		failed = failed + 1
		-- The logger may not exist yet, and a load failure is exactly the case
		-- where it might be the thing that failed. Go straight to the console.
		log("[Enhanced Team AI (loud)] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
	end
end

-- core: no dependencies beyond each other, in this order
load_module("core/util.lua")       -- clamp, sorted_keys, alive_unit, try
load_module("core/log.lua")        -- leveled logging, quiet by default
load_module("core/events.lua")     -- pub/sub for gate transitions
load_module("core/config.lua")     -- the settings schema and its persistence
load_module("core/profiles.lua")   -- named tuning presets
load_module("core/budget.lua")     -- per-tick ceiling and shed ladder
load_module("core/blackboard.lua") -- the only channel to the engine wrappers

-- the gate, then the machinery that reacts to it
load_module("gate.lua")            -- host + not stealth + alarm raised
load_module("patch/apply.lua")     -- the only writer of engine tables
load_module("patch/interop.lua")   -- optional Auto Loot Bots handshake

-- world: reads the engine into plain records, once per tick
load_module("world/geometry.lua")
load_module("world/roster.lua")
load_module("world/threats.lua")

-- analysis and command: pure, no engine at all
load_module("analysis/threat_score.lua")
load_module("analysis/target_matrix.lua")
load_module("command/focus_fire.lua")
load_module("command/roles.lua")
load_module("command/commander.lua")

-- tactics: the engine adapters. Each registers its seam; none installs it.
load_module("tactics/priority.lua")
load_module("tactics/cadence.lua")
load_module("tactics/cover.lua")

-- the tick, and the console surface
load_module("controller.lua")
load_module("diagnostics.lua")

if ETAL.config then
	ETAL.config:load()
	if ETAL.log then ETAL.log:set_level(ETAL.config:get("log_level")) end
end

ETAL._loaded = failed == 0

if failed > 0 then
	log(string.format("[Enhanced Team AI (loud)] %d of %d modules failed to load; the mod is inert.",
		failed, loaded + failed))
elseif ETAL.log then
	ETAL.log:info(ETAL.log.SUB.boot, "v%s loaded (%d modules)", ETAL.VERSION, loaded)
end
