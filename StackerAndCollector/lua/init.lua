-- Stacker And Collector :: bootstrap
--
-- Loaded (idempotently) from every hook entry point -- boot.lua, which is
-- attached to both the tweak-data and the player-manager load points, and
-- menu.lua -- so the mod is fully initialised whichever one runs first.
-- Creates the single global namespace, loads the modules in dependency order,
-- then restores persisted settings. Guarded so the body only ever runs once;
-- installing the game hooks is deliberately NOT done here, because that has to
-- stay repeatable (see boot.lua).

if _G.StackerAndCollector and _G.StackerAndCollector._loaded then
	return
end

_G.StackerAndCollector = _G.StackerAndCollector or {}
local SNC = _G.StackerAndCollector

SNC.VERSION = "1.1.0"
-- Capture the mod folder from whichever hook loaded us first. ModPath is absent
-- under the headless test harness, which sets mod_path itself.
SNC.mod_path = SNC.mod_path or rawget(_G, "ModPath")

local failed = 0

local function load_module(rel)
	local ok, err = pcall(dofile, SNC.mod_path .. "lua/" .. rel)
	if ok then
		return
	end
	failed = failed + 1
	-- The logger is the first module loaded, so it exists for every failure but
	-- its own; fall back to the raw BLT log for that one case.
	local emit = rawget(_G, "log")
	if type(emit) == "function" then
		emit("[Stacker And Collector] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
	end
end

load_module("log.lua")     -- leveled logger, silent by default
load_module("config.lua")  -- settings: defaults, validation, persistence
load_module("catalog.lua") -- which specials count as carriable pickups
load_module("patch.lua")   -- the tweak-data mutation itself
load_module("hooks.lua")   -- the three chained SuperBLT hooks

if failed == 0 then
	SNC.config:load()
	SNC.log:info("v%s loaded", SNC.VERSION)
end

SNC._loaded = true
