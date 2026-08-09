-- Civilian Intelligence :: bootstrap
--
-- Loaded (idempotently) from every hook entry point -- boot.lua, menu.lua
-- and attach_civilian.lua -- so the mod is fully initialised
-- whichever runs first. Creates the single global namespace, loads every module in
-- dependency order, then applies persisted settings. Guarded so it only ever runs
-- once.
--
-- A module that fails to load is reported and skipped rather than being fatal: a
-- half-loaded mod that stands down is far better than one that takes the game with
-- it, and the capability probe will decline to install anything it cannot support.

if _G.CivilianIntelligence and _G.CivilianIntelligence._loaded then
	return
end

_G.CivilianIntelligence = _G.CivilianIntelligence or {}
local CI = _G.CivilianIntelligence

CI.VERSION = "1.1.0"
-- Captured from whichever hook loaded us first.
CI.mod_path = CI.mod_path or ModPath

local loaded, failed = 0, 0

local function load_module(rel)
	local ok, err = pcall(dofile, CI.mod_path .. "lua/" .. rel)
	if ok then
		loaded = loaded + 1
	else
		failed = failed + 1
		-- The logger may not exist yet, and this is exactly the case where the
		-- message must get out regardless, so it goes straight to the engine sink.
		local sink = rawget(_G, "log")
		if type(sink) == "function" then
			sink("[CI] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
		end
	end
end

-- Order matters only where a module reads another at load time. profiles.lua derives
-- its key list from config.SPEC, so config must precede it; everything else resolves
-- its dependencies lazily and follows plain dependency order.
load_module("log.lua")               -- leveled logger, off by default
load_module("core/util.lua")         -- guarded primitives (every other module leans on these)
load_module("config.lua")            -- settings spec, validation, persistence
load_module("config/profiles.lua")   -- named presets, written through config.set
load_module("core/rng.lua")          -- the mod's own generator; math.random is never used
load_module("core/capabilities.lua") -- runtime feature detection
load_module("core/budget.lua")       -- the per-frame ceiling on mod work

-- The cognitive model. No engine access; a boundary test enforces that.
load_module("mind/memory.lua")       -- what a civilian saw, decaying
load_module("mind/persona.lua")      -- how this civilian differs from the next
load_module("mind/appraisal.lua")    -- memory + personality -> confidence, fear
load_module("mind/decide.lua")       -- appraisal -> bounded adjustments to vanilla

-- The engine boundary. runtime/percept is the only module that interprets live
-- civilian state; runtime/actuator the only one that writes back.
load_module("runtime/percept.lua")    -- what a civilian legitimately perceived
load_module("runtime/registry.lua")   -- one memory per civilian, disposed of amortised
load_module("runtime/actuator.lua")   -- the timing levers (1, 2, 4)
load_module("runtime/submission.lua") -- the intimidation bracket (lever 5)
load_module("runtime/controller.lua") -- orchestration and the stand-down gate
load_module("runtime/hooks.lua")      -- SuperBLT hook installation
load_module("selftest.lua")           -- CivilianIntelligence.selftest() in-game check

-- Settings are read once, here. The stored per-knob values are the truth: the
-- profile index is a record of which preset the player last chose, NOT something to
-- re-apply at load. Re-applying it would silently discard every individual override
-- made after choosing the preset.
-- Guarded, because everything above is allowed to fail. If log.lua or config.lua
-- did not load, an unguarded CI.config.load() here would raise out of the dofile in
-- whichever entry point ran first -- SuperBLT would abort that script, _loaded would
-- stay false, and the next entry point would re-run the whole load and re-install
-- hooks from scratch. A half-broken install has to stand down, not thrash.
if CI.config then pcall(CI.config.load) end

CI._loaded = true

if CI.log then
	CI.log:info("loaded v%s -- %d modules%s", CI.VERSION, loaded,
		failed > 0 and string.format(", %d FAILED", failed) or "")
end
