-- Auto Loot Bots :: unit tests for the derived-warning watchdog
--
-- The watchdog turns state that is *wrong* into a warning, rather than waiting for
-- a human to notice bots standing around. Its two hard constraints:
--
--   * one warning per condition instance. These checks run every second; a
--     condition that persists for a minute must not produce sixty lines.
--   * it reuses the invariants the self-test already defines. Two independent
--     copies of "what does a consistent reservation table look like" would drift.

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
mock.load("core/blackboard.lua")
mock.load("logging/invariants.lua")
mock.load("logging/watchdog.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local INV = ALB.log_invariants
local W = ALB.watchdog

local function configure(over)
	ALB.settings = ALB.settings or {}
	ALB.settings.log_level = L.INFO
	ALB.settings.log_subsystems = ""
	ALB.settings.log_ring = true
	ALB.settings.log_ring_size = 64
	ALB.settings.log_watchdog = true
	for k, v in pairs(over or {}) do ALB.settings[k] = v end
	L:configure()
	ALB.log_sinks:reconfigure()
	ALB.log_sinks:ring_reset(64)
	W:reset()
end

local function warnings(text)
	local n = 0
	for _, r in ipairs(ALB.log_sinks:tail(64)) do
		if r.sub == "watchdog" and (not text or tostring(r.msg):find(text, 1, true)) then
			n = n + 1
		end
	end
	return n
end

--== invariants: reservation table ===========================================

T.test("a consistent reservation table reports no problems", function()
	ALB.assignment = { reserved = { bag1 = "bot1" }, bot_bag = { bot1 = "bag1" } }
	T.eq(#INV.check_reservations(), 0)
end)

T.test("a bag reserved to a bot the reverse index disagrees about is reported", function()
	ALB.assignment = { reserved = { bag1 = "bot1" }, bot_bag = { bot1 = "bag_other" } }
	local problems = INV.check_reservations()
	T.eq(#problems, 1)
	T.truthy(problems[1]:find("bag1", 1, true), "got: " .. problems[1])
end)

T.test("two bots holding the same bag is reported as a duplicate reservation", function()
	ALB.assignment = {
		reserved = { bag1 = "bot2" },
		bot_bag = { bot1 = "bag1", bot2 = "bag1" },
	}
	local problems = INV.check_reservations()
	T.truthy(#problems > 0, "a double-claimed bag must be reported")
end)

--== invariants: duplicate jobs ==============================================

T.test("two jobs on the same bag are reported", function()
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "bagX", phase = "pickup" },
		bot2 = { bag_key = "bagX", phase = "pickup" },
	} }
	local problems = INV.check_jobs()
	T.truthy(#problems > 0, "a duplicated bag job must be reported")
	T.truthy(problems[1]:find("bagX", 1, true), "got: " .. problems[1])
end)

T.test("distinct jobs on distinct bags report nothing", function()
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "bagA", phase = "pickup" },
		bot2 = { bag_key = "bagB", phase = "deliver" },
	} }
	T.eq(#INV.check_jobs(), 0)
end)

T.test("a job in an unrecognised phase is reported as an invalid state", function()
	ALB.jobs = { by_bot = { bot1 = { bag_key = "bagA", phase = "teleporting" } } }
	local problems = INV.check_jobs()
	T.truthy(#problems > 0, "an unknown phase must be reported")
	T.truthy(problems[1]:find("teleporting", 1, true), "got: " .. problems[1])
end)

--== invariants: blackboard ==================================================

T.test("a blackboard whose two indexes disagree is reported", function()
	ALB.blackboard._owner = { res1 = "bot1" }
	ALB.blackboard._owned = {}
	T.truthy(#INV.check_blackboard() > 0)
end)

T.test("a consistent blackboard reports nothing", function()
	ALB.blackboard._owner = { res1 = "bot1" }
	ALB.blackboard._owned = { bot1 = { res1 = true } }
	T.eq(#INV.check_blackboard(), 0)
end)

--== watchdog: reporting discipline ==========================================

T.test("a detected problem is warned about once, not on every check", function()
	configure()
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "dupe", phase = "pickup" },
		bot2 = { bag_key = "dupe", phase = "pickup" },
	} }
	for t = 1, 10 do W:tick(t * 2) end
	T.eq(warnings("dupe"), 1, "a persistent condition must warn exactly once")
end)

T.test("a problem that clears and returns warns again", function()
	configure()
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "dupe", phase = "pickup" },
		bot2 = { bag_key = "dupe", phase = "pickup" },
	} }
	W:tick(2)
	ALB.jobs = { by_bot = {} }
	W:tick(4)
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "dupe", phase = "pickup" },
		bot2 = { bag_key = "dupe", phase = "pickup" },
	} }
	W:tick(6)
	T.eq(warnings("dupe"), 2, "a recurring condition should be reported again")
end)

T.test("a healthy session produces no warnings at all", function()
	configure()
	ALB.jobs = { by_bot = { bot1 = { bag_key = "bagA", phase = "pickup" } } }
	ALB.assignment = { reserved = { bagA = "bot1" }, bot_bag = { bot1 = "bagA" } }
	ALB.blackboard._owner = {}
	ALB.blackboard._owned = {}
	for t = 1, 5 do W:tick(t * 2) end
	T.eq(warnings(), 0, "nothing should be reported on a consistent state")
end)

T.test("the watchdog throttles itself rather than checking every scan", function()
	configure()
	local checks = 0
	local restore = INV.check_jobs
	INV.check_jobs = function() checks = checks + 1 return {} end
	for _ = 1, 20 do W:tick(1.0) end   -- same timestamp: no interval has elapsed
	INV.check_jobs = restore
	T.eq(checks, 1, "repeated ticks inside the interval must not re-run the checks")
end)

--== watchdog: stuck bots and excessive retries ==============================

T.test("a bot stuck in one phase past the deadlock threshold is reported", function()
	configure()
	ALB.jobs = { by_bot = { bot1 = { id = 5, bag_key = "bagA", phase = "pickup" } } }
	W:tick(2)
	T.eq(warnings("deadlock"), 0, "a young job is not a deadlock")
	W:tick(2 + W.DEADLOCK_SECONDS + 1)
	T.eq(warnings("deadlock"), 1, "a job frozen past the threshold must be reported")
end)

T.test("a job that changes phase resets its deadlock timer", function()
	configure()
	local jobs = { by_bot = { bot1 = { id = 5, bag_key = "bagA", phase = "pickup" } } }
	ALB.jobs = jobs
	W:tick(2)
	jobs.by_bot.bot1.phase = "deliver"
	W:tick(2 + W.DEADLOCK_SECONDS + 1)
	T.eq(warnings("deadlock"), 0, "progress must clear the deadlock timer")
end)

T.test("excessive delivery retries on one bag are reported", function()
	configure()
	ALB.jobs = { by_bot = {
		bot1 = { id = 5, bag_key = "bagA", phase = "deliver", deliver_attempts = 99 },
	} }
	W:tick(2)
	T.truthy(warnings("retries") > 0, "a bag being retried excessively must be reported")
end)

--== watchdog: enablement ====================================================

T.test("the watchdog disables itself when its setting is off", function()
	configure({ log_watchdog = false })
	T.falsy(W.enabled, "the registry must skip a disabled watchdog")
end)

T.test("the watchdog disables itself when logging is off entirely", function()
	configure({ log_level = L.OFF })
	T.falsy(W.enabled, "production mode must switch the watchdog off")
end)

T.test("the watchdog registers itself as a manager", function()
	T.eq(W.name, "watchdog")
	T.truthy(ALB.registry:get("watchdog"), "the watchdog should be registered")
end)

--============================================================================
-- a bot holding on purpose is not deadlocked
--============================================================================
-- Observed in a live heist: three bots carrying bags with no reachable drop-off
-- were reported as deadlocked for nearly three minutes while behaving entirely
-- correctly. A deadlock means "should be progressing and is not"; `await_dest`
-- means "correctly not progressing", and the loot layer already reports the
-- condition in its own words. A warning that cries wolf during correct behaviour
-- teaches the reader to ignore warnings.

-- The watchdog is inert unless logging is on and log_watchdog is set, so each
-- test below enables it explicitly. Without this the first test would pass
-- vacuously -- asserting "no deadlock was reported" while nothing ran at all.
local function armed()
	ALB.settings.log_level = ALB.logger.INFO
	ALB.settings.log_watchdog = true
	ALB.logger:configure()
	W:reset()
	T.truthy(W.enabled, "the watchdog must actually be running for this to mean anything")
end

T.test("a job held in await_dest is never reported as a deadlock", function()
	armed()
	ALB.jobs = { by_bot = { A = { phase = "await_dest", bag_key = "bag1", id = 1 } } }
	W:tick(0)
	for t = 1, 400 do W:tick(t) end
	for _, problem in ipairs(W:active_problems()) do
		T.falsy(problem:find("deadlock", 1, true),
			"holding for a drop-off is correct behaviour, not a deadlock: " .. problem)
	end
end)

T.test("a job genuinely stuck in a travelling phase is still reported", function()
	-- The counterpart: suppressing the holding phase must not blunt the detector.
	armed()
	ALB.jobs = { by_bot = { A = { phase = "deliver", bag_key = "bag1", id = 1 } } }
	W:tick(0)
	for t = 1, 400 do W:tick(t) end
	local found = false
	for _, problem in ipairs(W:active_problems()) do
		if problem:find("deadlock", 1, true) then found = true end
	end
	T.truthy(found, "a bot that should be moving and is not must still be flagged")
end)

T.test("leaving the holding phase restarts the deadlock clock rather than firing at once", function()
	armed()
	local job = { phase = "await_dest", bag_key = "bag1", id = 1 }
	ALB.jobs = { by_bot = { A = job } }
	for t = 0, 400 do W:tick(t) end
	job.phase = "deliver"
	W:tick(401)
	for _, problem in ipairs(W:active_problems()) do
		T.falsy(problem:find("deadlock", 1, true),
			"time spent correctly holding must not count against the new phase")
	end
end)
