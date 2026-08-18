-- Enhanced Police AI :: bootstrap
--
-- Loaded (idempotently) from both hook entry points -- boot.lua (gamesetup) and
-- menu.lua (menumanager) -- so the mod is fully initialised whichever runs first.
-- Creates the single global namespace, loads every module in dependency order,
-- then applies persisted settings. Guarded so it only ever runs once.
--
-- A module that fails to load is reported and skipped rather than being fatal: a
-- half-loaded mod that stands down is far better than one that takes the game with
-- it, and the capability probe will decline to install anything it cannot support.

if _G.EnhancedPoliceAI and _G.EnhancedPoliceAI._loaded then
	return
end

_G.EnhancedPoliceAI = _G.EnhancedPoliceAI or {}
local EPA = _G.EnhancedPoliceAI

EPA.VERSION = "1.0.1"
-- Captured from whichever hook loaded us first.
EPA.mod_path = EPA.mod_path or _G.ModPath

-- Dependency order. Everything resolves its dependencies at load time, so this is
-- a straight bottom-up list: guards, then settings, then the pure decision core,
-- then the engine boundary, then the orchestration that drives it.
EPA.MODULES = {
	"log.lua",                    -- leveled logger, off by default
	"core/util.lua",              -- guarded primitives (every other module leans on these)
	"config.lua",                 -- settings spec, validation, presets, persistence
	"core/capabilities.lua",      -- runtime feature detection
	"core/budget.lua",            -- per-cycle work accounting and the degradation ladder
	"core/session.lua",           -- per-heist and per-assault state

	-- The pure decision core. No engine access; a boundary test enforces that.
	--
	-- This list is documentation, not a dependency mechanism: no module captures a
	-- sibling at load time, so reordering it cannot break anything. It shipped
	-- broken once because the opposite was assumed -- see tactics/coordination.lua.
	"tactics/threat.lua",         -- what each crew member is worth pressuring
	"tactics/roles.lua",          -- what each squad is good for
	"tactics/regroup.lua",        -- when a squad is spent and should withdraw
	"tactics/coordination.lua",   -- who fixes, who moves, who breaches
	"tactics/pacing.lua",         -- when a squad has waited long enough to commit
	"tactics/suppression.lua",    -- when smoke and flashbangs are worth spending
	"tactics/plan.lua",           -- composes the above into one plan per cycle

	"runtime/snapshot.lua",       -- the ONLY module that reads the live game
	"runtime/tactics_map.lua",    -- per-unit tactics clone-on-write
	"runtime/shaping.lua",        -- the ONLY module that writes to the live game
	"runtime/controller.lua",     -- the gate, the cycle, the budget, the fuse
	"runtime/hooks.lua",          -- SuperBLT hook installation

	"selftest.lua",               -- EnhancedPoliceAI.selftest() in-game invariant check
}

local modules = EPA.MODULES_OVERRIDE or EPA.MODULES

EPA._load_count = 0
EPA._load_failures = 0
EPA._load_failed_names = {}

local function load_module(rel)
	local ok, err = pcall(dofile, EPA.mod_path .. "lua/" .. rel)
	if ok then
		EPA._load_count = EPA._load_count + 1
	else
		EPA._load_failures = EPA._load_failures + 1
		EPA._load_failed_names[#EPA._load_failed_names + 1] = rel
		-- The logger may not exist yet, and this is exactly the case where the
		-- message must get out regardless, so it goes straight to the engine sink.
		local sink = rawget(_G, "log")
		if type(sink) == "function" then
			sink("[EPA] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
		end
	end
end

for _, rel in ipairs(modules) do
	load_module(rel)
end

if EPA.config then
	EPA.config.load()
end

EPA._loaded = true

if EPA.log then
	EPA.log:info("loaded v%s -- %d modules%s", EPA.VERSION, EPA._load_count,
		EPA._load_failures > 0 and string.format(", %d FAILED", EPA._load_failures) or "")
end
