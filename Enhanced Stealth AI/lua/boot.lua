-- Enhanced Stealth AI -- bootstrap.
--
-- Idempotent. Every hook file dofile()s this before touching anything, so the
-- load order between hook files does not matter.

if _G.EnhancedStealthAI and _G.EnhancedStealthAI._booted then
	return
end

_G.EnhancedStealthAI = _G.EnhancedStealthAI or {}

local ESAI = _G.EnhancedStealthAI

ESAI.VERSION = "1.0.0"
ESAI.LOG_PREFIX = "[EnhancedStealthAI]"

-- ModPath is provided by SuperBLT while a hook script runs. The test harness
-- sets ESAI.mod_path itself, so never overwrite an existing value.
ESAI.mod_path = ESAI.mod_path or _G.ModPath

if not ESAI.mod_path then
	if _G.log then
		_G.log("[EnhancedStealthAI] FATAL: no ModPath available, cannot boot")
	end

	return
end

local function raw_emit(msg)
	if _G.log then
		_G.log(msg)
	else
		print(msg)
	end
end

local function load_module(rel_path)
	local full = ESAI.mod_path .. rel_path
	local ok, err = pcall(dofile, full)

	if not ok then
		-- Loud on purpose: a half-loaded mod must never look like a working one.
		raw_emit(string.format("%s FATAL: failed to load %s -- %s", ESAI.LOG_PREFIX, tostring(rel_path), tostring(err)))
		ESAI._load_failed = true
	end

	return ok
end

-- Order matters: later modules read earlier ones at load time.
load_module("lua/log.lua")
load_module("lua/profiles.lua")
load_module("lua/fairness.lua")
load_module("lua/config.lua")
load_module("lua/board.lua")
load_module("lua/dispatch.lua")

-- Set unconditionally so a failed boot is not retried by every hook file.
ESAI._booted = true

if ESAI._load_failed then
	ESAI.enabled = false

	raw_emit(ESAI.LOG_PREFIX .. " disabled: one or more modules failed to load")
else
	ESAI.enabled = true

	if ESAI.Config then
		ESAI.Config:load()
	end

	if ESAI.Log then
		ESAI.Log:info("booted v%s, profile=%s", ESAI.VERSION, ESAI.Config and ESAI.Config:profile_id() or "?")
	end
end
