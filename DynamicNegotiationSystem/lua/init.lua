-- Dynamic Negotiation System :: bootstrap
--
-- Loaded (idempotently) from both hook entry points -- boot.lua (gamesetup) and
-- menu.lua (menumanager) -- so the mod is fully initialised whichever runs first.
-- Creates the single global namespace, loads every module in dependency order,
-- then applies persisted settings. Guarded so it only ever runs once.
--
-- A module that fails to load is reported and skipped rather than being fatal: a
-- half-loaded mod that stands down is far better than one that takes the game with
-- it, and the capability probe will decline to install anything it cannot support.

if _G.DynamicNegotiation and _G.DynamicNegotiation._loaded then
	return
end

_G.DynamicNegotiation = _G.DynamicNegotiation or {}
local DNS = _G.DynamicNegotiation

DNS.VERSION = "1.0.1"
-- Captured from whichever hook loaded us first.
DNS.mod_path = DNS.mod_path or ModPath

local loaded, failed = 0, 0

local function load_module(rel)
	local ok, err = pcall(dofile, DNS.mod_path .. "lua/" .. rel)
	if ok then
		loaded = loaded + 1
	else
		failed = failed + 1
		-- The logger may not exist yet, and this is exactly the case where the
		-- message must get out regardless, so it goes straight to the engine sink --
		-- but only when that sink is really there. Reporting a load failure must not
		-- itself raise, or the diagnostic becomes the crash.
		local engine_log = rawget(_G, "log")
		if type(engine_log) == "function" then
			engine_log("[DNS] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
		end
	end
end

-- Order matters only where a module captures another at load time. Everything
-- below resolves its dependencies at load, so this is a straight dependency order:
-- guards, then settings, then the pure decision core, then the engine boundary,
-- then the levers, then the orchestration that drives them.
load_module("log.lua")                    -- leveled logger, off by default
load_module("core/util.lua")              -- guarded primitives (every other module leans on these)
load_module("config.lua")                 -- settings spec, validation, persistence
load_module("core/session.lua")           -- per-heist state: spent leverage, budget, overrides
load_module("core/capabilities.lua")      -- runtime feature detection

-- The pure decision core. No engine access; a boundary test enforces that.
load_module("negotiation/weights.lua")    -- what a hostage is worth
load_module("negotiation/value.lua")      -- the negotiation value itself
load_module("negotiation/policy.lua")     -- value -> lever settings, with the caps

load_module("runtime/snapshot.lua")       -- the ONLY module that reads the live game

-- The levers. Each acts on objects it is handed and nothing else.
load_module("levers/anticipation.lua")    -- longer stand-off before the assault
load_module("levers/force.lua")           -- fewer attackers committed to it
load_module("levers/control_window.lua")  -- longer negotiation window after it
load_module("levers/trade.lua")           -- trading continues under fire

load_module("runtime/controller.lua")     -- orchestration: the vanilla boundaries
load_module("runtime/hooks.lua")          -- SuperBLT hook installation
load_module("selftest.lua")               -- DNS.selftest() in-game invariant check

DNS.config.load()

DNS._loaded = true
-- Guarded: log.lua is itself one of the modules that can fail to load, and this line
-- is reached precisely in that case.
if DNS.log then
	DNS.log:info("loaded v%s -- %d modules%s", DNS.VERSION, loaded,
		failed > 0 and string.format(", %d FAILED", failed) or "")
end
