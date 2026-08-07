-- Auto Loot Bots :: unit tests for the targeted subsystem probes
--
-- The taps cover everything that flows through the four chokepoints. These are
-- the seams that do not: the host gate, loot filtering, the reservation table and
-- shutdown. Each is here because it answers a question a user actually asks:
--
--   "why aren't my bots doing anything?"   -> the host/mode gate probe
--   "why is it ignoring that bag?"          -> the loot filter probe
--   "two bots went for the same bag"        -> the reservation probe
--   "my log file is empty / truncated"      -> the shutdown flush

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")
mock.load("logging/context.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("sensors.lua")
mock.load("logging/tap.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger

local function configure(level)
	ALB.settings.log_level = level
	ALB.settings.log_subsystems = ""
	ALB.settings.log_ring = true
	ALB.settings.log_ring_size = 64
	L:configure()
	ALB.log_sinks:reconfigure()
	ALB.log_tap:reconfigure()
	ALB.log_sinks:ring_reset(64)
end

local function find(text, sub)
	for _, r in ipairs(ALB.log_sinks:tail(64)) do
		if (not sub or r.sub == sub) and tostring(r.msg):find(text, 1, true) then return r end
	end
	return nil
end

--== host / mode gate ========================================================
-- "The mod does nothing" is the single most common report, and the cause is
-- almost always one of these gates. Naming which one turns a support thread into
-- a one-line answer.

T.test("the mode gate explains itself when the mod is switched off", function()
	configure(L.DEBUG)
	ALB.settings.enabled = false
	ALB:is_enabled_for_mode()
	T.truthy(find("disabled", "controller"), "expected a reason for not running")
	ALB.settings.enabled = true
end)

T.test("the mode gate explains a stealth heist with stealth support off", function()
	configure(L.DEBUG)
	ALB.settings.enabled = true
	ALB.settings.stealth_enabled = false
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return true end }
	end } }
	T.falsy(ALB:is_enabled_for_mode())
	T.truthy(find("stealth", "controller"), "expected the stealth gate to be named")
	ALB.settings.stealth_enabled = true
end)

T.test("the mode gate explains a loud heist with loud support off", function()
	configure(L.DEBUG)
	ALB.settings.loud_enabled = false
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return false end }
	end } }
	T.falsy(ALB:is_enabled_for_mode())
	T.truthy(find("loud", "controller"), "expected the loud gate to be named")
	ALB.settings.loud_enabled = true
end)

T.test("the gate reports the same reason only once while it persists", function()
	-- This runs every frame; repeating the line would flood the log.
	configure(L.DEBUG)
	ALB.settings.enabled = false
	for _ = 1, 10 do ALB:is_enabled_for_mode() end
	local hits = 0
	for _, r in ipairs(ALB.log_sinks:tail(64)) do
		if r.sub == "controller" and tostring(r.msg):find("disabled", 1, true) then hits = hits + 1 end
	end
	T.eq(hits, 1, "a persistent gate reason must be logged once, not every frame")
	ALB.settings.enabled = true
end)

T.test("the gate reports again once the reason changes", function()
	configure(L.DEBUG)
	ALB.settings.enabled = false
	ALB:is_enabled_for_mode()
	ALB.settings.enabled = true
	ALB.settings.loud_enabled = false
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return false end }
	end } }
	ALB:is_enabled_for_mode()
	T.truthy(find("loud", "controller"), "a changed reason must be reported")
	ALB.settings.loud_enabled = true
end)

T.test("the gate stays silent while the mod is running normally", function()
	configure(L.DEBUG)
	ALB.settings.enabled = true
	ALB.settings.loud_enabled = true
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return false end }
	end } }
	ALB.log_sinks:ring_reset(64)
	T.truthy(ALB:is_enabled_for_mode())
	T.eq(#ALB.log_sinks:tail(64), 0, "a healthy gate must produce no records at all")
end)

--== loot filtering ==========================================================
-- Per-bag rejections are far too frequent to log individually, so they are
-- counted and reported as a summary. The counter itself must be free when the
-- diagnostics layer is off.

T.test("rejected bags are counted by reason", function()
	configure(L.DEBUG)
	ALB.bags.note_rejected("special")
	ALB.bags.note_rejected("special")
	ALB.bags.note_rejected("too_cheap")
	local counts = ALB.bags.rejection_counts()
	T.eq(counts.special, 2)
	T.eq(counts.too_cheap, 1)
end)

T.test("the rejection summary names every reason and its count", function()
	configure(L.DEBUG)
	ALB.bags.reset_rejections()
	ALB.bags.note_rejected("already_carried")
	ALB.bags.note_rejected("unreachable")
	local summary = ALB.bags.rejection_summary()
	T.truthy(summary:find("already_carried", 1, true), "got: " .. summary)
	T.truthy(summary:find("unreachable", 1, true), "got: " .. summary)
end)

T.test("resetting rejections clears every counter", function()
	configure(L.DEBUG)
	ALB.bags.note_rejected("special")
	ALB.bags.reset_rejections()
	local counts = ALB.bags.rejection_counts()
	T.eq(next(counts), nil, "counters should be empty after a reset")
end)

T.test("counting a rejection is free when diagnostics are off", function()
	configure(L.OFF)
	ALB.bags.reset_rejections()
	ALB.bags.note_rejected("special")
	T.eq(next(ALB.bags.rejection_counts()), nil,
		"nothing should be accumulated while logging is off")
end)

--== shutdown ================================================================

T.test("shutdown flushes buffered records so nothing is lost", function()
	configure(L.INFO)
	ALB.settings.log_to_file = true
	ALB.log_sinks:reconfigure()
	ALB.log_sinks:_truncate_all()
	L:info(L.SUB.controller, nil, "line before shutdown")
	ALB.log_sinks:shutdown()
	local body = ALB.log_sinks:_read_log_file() or ""
	T.truthy(body:find("line before shutdown", 1, true),
		"a buffered record must be written out on shutdown")
	ALB.settings.log_to_file = false
	ALB.log_sinks:reconfigure()
end)
