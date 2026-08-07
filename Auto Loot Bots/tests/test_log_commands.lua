-- Auto Loot Bots :: unit tests for the developer debug commands
--
-- These are what someone types into the SuperBLT console (or clicks in the
-- options menu) when the bots are misbehaving right now. Two properties matter
-- more than the exact wording of any dump:
--
--   * they never throw. A dump is used when something is already wrong, which is
--     exactly when state is half-built, units are dead and managers are missing.
--     A command that errors in that situation is worse than useless.
--   * they say "none" rather than nothing. An empty dump that prints no lines is
--     indistinguishable from a command that silently failed.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")
mock.load("logging/context.lua")
mock.load("logging/metrics.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("core/blackboard.lua")
mock.load("logging/invariants.lua")
mock.load("logging/watchdog.lua")
mock.load("logging/commands.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local DBG = ALB.dbg

ALB.settings = ALB.settings or {}
ALB.settings.log_level = L.INFO
ALB.settings.log_subsystems = ""
ALB.settings.log_ring = true
ALB.settings.log_ring_size = 128
ALB.settings.log_watchdog = true
L:configure()
ALB.log_sinks:reconfigure()

local COMMANDS = { "scheduler", "reservations", "jobs", "bots", "mission",
	"nav", "perf", "watchdog", "settings", "all" }

local function output(fn, ...)
	mock.clear_log()
	local result = fn(...)
	return table.concat(mock.log_lines(), "\n") .. "\n" .. tostring(result)
end

--== every command exists and is safe on empty state =========================

T.test("every documented command is present on ALB.dbg", function()
	for _, name in ipairs(COMMANDS) do
		T.eq(type(DBG[name]), "function", "missing command: ALB.dbg." .. name)
	end
	T.eq(type(DBG.tail), "function")
	T.eq(type(DBG.help), "function")
end)

T.test("every command survives being run against completely empty state", function()
	for _, name in ipairs(COMMANDS) do
		local ok, err = pcall(DBG[name], DBG)
		T.truthy(ok, "ALB.dbg." .. name .. " threw on empty state: " .. tostring(err))
	end
end)

T.test("every command produces visible output even with nothing to report", function()
	for _, name in ipairs(COMMANDS) do
		local text = output(function() return DBG[name](DBG) end)
		T.truthy(#text > 5, "ALB.dbg." .. name .. " produced no visible output")
	end
end)

--== jobs ====================================================================

T.test("the jobs dump lists each live job with its id, bag and phase", function()
	ALB.jobs = { by_bot = {
		bot1 = { id = 7, bag_key = "bagA", phase = "deliver", deliver_attempts = 2 },
	} }
	local text = output(function() return DBG:jobs() end)
	T.truthy(text:find("bagA", 1, true), "got: " .. text)
	T.truthy(text:find("deliver", 1, true), "got: " .. text)
	T.truthy(text:find("7", 1, true), "the job id should appear: " .. text)
end)

T.test("the jobs dump says so explicitly when there are none", function()
	ALB.jobs = { by_bot = {} }
	local text = output(function() return DBG:jobs() end)
	T.truthy(text:lower():find("none", 1, true) or text:find("0", 1, true), "got: " .. text)
end)

--== reservations ============================================================

T.test("the reservation dump shows the bag-to-bot table", function()
	ALB.assignment = { reserved = { bagA = "bot1" }, bot_bag = { bot1 = "bagA" } }
	local text = output(function() return DBG:reservations() end)
	T.truthy(text:find("bagA", 1, true), "got: " .. text)
	T.truthy(text:find("bot1", 1, true), "got: " .. text)
end)

T.test("the reservation dump flags an inconsistent table rather than printing it plainly", function()
	ALB.assignment = { reserved = { bagA = "bot1" }, bot_bag = { bot1 = "bagB" } }
	local text = output(function() return DBG:reservations() end)
	T.truthy(text:lower():find("mismatch", 1, true) or text:lower():find("problem", 1, true),
		"an inconsistency should be called out: " .. text)
end)

--== watchdog ================================================================

T.test("the watchdog dump lists outstanding problems", function()
	ALB.jobs = { by_bot = {
		bot1 = { bag_key = "dupe", phase = "pickup" },
		bot2 = { bag_key = "dupe", phase = "pickup" },
	} }
	ALB.watchdog:reset()
	ALB.watchdog:tick(100)
	local text = output(function() return DBG:watchdog() end)
	T.truthy(text:find("dupe", 1, true), "an outstanding problem should be listed: " .. text)
end)

--== settings ================================================================

T.test("the settings dump reports the diagnostics configuration", function()
	local text = output(function() return DBG:settings() end)
	T.truthy(text:find("log_level", 1, true), "got: " .. text)
end)

--== tail ====================================================================

T.test("tail replays the most recent records from the flight recorder", function()
	ALB.log_sinks:ring_reset(128)
	L:info(L.SUB.nav, nil, "first thing")
	L:info(L.SUB.nav, nil, "second thing")
	local text = output(function() return DBG:tail(5) end)
	T.truthy(text:find("first thing", 1, true), "got: " .. text)
	T.truthy(text:find("second thing", 1, true), "got: " .. text)
end)

T.test("tail explains itself when the flight recorder is switched off", function()
	ALB.settings.log_ring = false
	ALB.log_sinks:reconfigure()
	local text = output(function() return DBG:tail(5) end)
	T.truthy(#text > 5, "tail should still say something useful: " .. text)
	ALB.settings.log_ring = true
	ALB.log_sinks:reconfigure()
end)

--== help ====================================================================

T.test("help lists every available command", function()
	local text = output(function() return DBG:help() end)
	for _, name in ipairs(COMMANDS) do
		T.truthy(text:find(name, 1, true), "help does not mention " .. name)
	end
end)

--== dumps work with logging switched off ====================================

T.test("a dump still works in production mode, because that is when it is needed", function()
	-- Someone reporting a bug has default settings. If the dump commands went
	-- silent at log_level OFF they would be useless exactly when they matter.
	ALB.settings.log_level = L.OFF
	L:configure()
	local text = output(function() return DBG:jobs() end)
	T.truthy(#text > 5, "a dump must produce output even with logging off: " .. text)
	ALB.settings.log_level = L.INFO
	L:configure()
end)
