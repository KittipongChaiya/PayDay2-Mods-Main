-- Auto Loot Bots :: unit tests for the structured logging core (logging/core.lua)
--
-- Covers the three things the core must guarantee:
--   1. save-file compatibility -- the numeric level constants must never move,
--      because users have `log_level=N` persisted in auto_loot_bots.txt;
--   2. the gate -- level + subsystem filtering, and that a gated-off call never
--      reaches a sink (which is what makes "disabled" actually free);
--   3. back-compat -- the v1..v4 `ALB.log:info/warn/debug/error/c` API keeps
--      producing byte-identical lines, so the 47 existing call sites are safe.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger

-- Collect dispatched records for assertions.
local function capture()
	local got = {}
	L:add_sink("test", function(rec) got[#got + 1] = rec end)
	return got
end

local function reset(level, subs)
	L:remove_sink("test")
	ALB.settings = ALB.settings or {}
	ALB.settings.log_level = level
	ALB.settings.log_subsystems = subs or ""
	L:configure()
	mock.clear_log()
end

--== level constants (save-file compatibility) ================================

T.test("level constants keep their historical numeric values", function()
	T.eq(L.OFF, 0)
	T.eq(L.ERROR, 1)
	T.eq(L.WARN, 2)
	T.eq(L.INFO, 3)
	T.eq(L.DEBUG, 4)
end)

T.test("TRACE is added above DEBUG so saved log_level values still mean the same level", function()
	T.eq(L.TRACE, 5)
end)

T.test("every level has a printable name", function()
	T.eq(L.LEVEL_NAME[L.ERROR], "ERROR")
	T.eq(L.LEVEL_NAME[L.WARN], "WARN")
	T.eq(L.LEVEL_NAME[L.INFO], "INFO")
	T.eq(L.LEVEL_NAME[L.DEBUG], "DEBUG")
	T.eq(L.LEVEL_NAME[L.TRACE], "TRACE")
end)

--== subsystem registry ======================================================

T.test("SUB exposes an id for every instrumented subsystem", function()
	local required = {
		"boot", "config", "controller", "mission", "loot", "reservation",
		"scheduler", "jobs", "nav", "delivery", "tasks", "drills", "ecm",
		"behavior", "threat", "combat", "priorities", "sync", "events",
		"registry", "perf", "watchdog", "cmd",
	}
	for _, id in ipairs(required) do
		T.truthy(L.SUB[id], "missing subsystem id: " .. id)
	end
end)

T.test("SUB ids are their own string value so they can be logged directly", function()
	T.eq(L.SUB.scheduler, "scheduler")
	T.eq(L.SUB.nav, "nav")
end)

--== the gate ================================================================

T.test("a call above the configured level is dropped before reaching a sink", function()
	reset(L.INFO)
	local got = capture()
	L:debug(L.SUB.nav, nil, "should not appear")
	T.eq(#got, 0)
end)

T.test("a call at or below the configured level reaches the sink", function()
	reset(L.INFO)
	local got = capture()
	L:info(L.SUB.nav, nil, "hello")
	T.eq(#got, 1)
	T.eq(got[1].msg, "hello")
end)

T.test("log_level OFF drops every level including ERROR", function()
	reset(L.OFF)
	local got = capture()
	L:error(L.SUB.nav, nil, "boom")
	L:info(L.SUB.nav, nil, "hi")
	T.eq(#got, 0)
end)

T.test("TRACE only reaches a sink at log_level TRACE", function()
	reset(L.DEBUG)
	local got = capture()
	L:trace(L.SUB.nav, nil, "too deep")
	T.eq(#got, 0)
	reset(L.TRACE)
	got = capture()
	L:trace(L.SUB.nav, nil, "now visible")
	T.eq(#got, 1)
end)

T.test("on() reports the same verdict as the level methods", function()
	reset(L.INFO)
	T.truthy(L:on(L.SUB.nav, L.INFO))
	T.falsy(L:on(L.SUB.nav, L.DEBUG))
end)

--== subsystem filtering =====================================================

T.test("an explicit subsystem filter admits only the listed subsystems", function()
	reset(L.DEBUG, "nav,jobs")
	local got = capture()
	L:debug(L.SUB.nav, nil, "kept")
	L:debug(L.SUB.scheduler, nil, "dropped")
	T.eq(#got, 1)
	T.eq(got[1].sub, "nav")
end)

T.test("an empty subsystem filter admits every subsystem", function()
	reset(L.DEBUG, "")
	local got = capture()
	L:debug(L.SUB.nav, nil, "a")
	L:debug(L.SUB.scheduler, nil, "b")
	T.eq(#got, 2)
end)

T.test("the subsystem filter tolerates spaces and unknown names", function()
	reset(L.DEBUG, " nav , not_a_subsystem ")
	local got = capture()
	L:debug(L.SUB.nav, nil, "kept")
	T.eq(#got, 1)
end)

--== record shape ============================================================

T.test("a record carries every required field", function()
	reset(L.TRACE)
	local got = capture()
	L:info(L.SUB.jobs, { bot = "bot7", ai_state = "carry", task = 42, bag = "bag3" }, "delivering")
	T.eq(#got, 1)
	local r = got[1]
	for _, f in ipairs({ "ts", "game_t", "frame", "tick", "sub", "lvl", "lvl_name",
		"bot", "ai_state", "task", "bag", "mission", "msg" }) do
		T.truthy(r[f] ~= nil, "record is missing field: " .. f)
	end
	T.eq(r.bot, "bot7")
	T.eq(r.ai_state, "carry")
	T.eq(r.task, 42)
	T.eq(r.bag, "bag3")
	T.eq(r.sub, "jobs")
	T.eq(r.lvl_name, "INFO")
end)

T.test("entity fields default to a placeholder when no context is given", function()
	reset(L.INFO)
	local got = capture()
	L:info(L.SUB.boot, nil, "no context here")
	T.eq(got[1].bot, "-")
	T.eq(got[1].bag, "-")
	T.eq(got[1].task, "-")
end)

T.test("the message is formatted only after the gate passes", function()
	reset(L.INFO)
	local formatted = 0
	local arg = setmetatable({}, { __tostring = function() formatted = formatted + 1 return "X" end })
	L:debug(L.SUB.nav, nil, "value=%s", arg)   -- gated off: must not format
	T.eq(formatted, 0)
	L:info(L.SUB.nav, nil, "value=%s", arg)    -- passes: formats once
	T.eq(formatted, 1)
end)

T.test("a format string with no arguments is passed through verbatim", function()
	reset(L.INFO)
	local got = capture()
	L:info(L.SUB.nav, nil, "unmatched %d specifier")
	T.eq(#got, 1)
	T.eq(got[1].msg, "unmatched %d specifier")
end)

T.test("a format string that does not match its arguments degrades instead of throwing", function()
	reset(L.INFO)
	local got = capture()
	L:info(L.SUB.nav, nil, "wants a number: %d", "not a number")
	T.eq(#got, 1)
	T.truthy(got[1].msg:find("wants a number"), "expected the raw format string as a fallback")
end)

--== sinks ===================================================================

T.test("multiple sinks each receive the record", function()
	reset(L.INFO)
	local a, b = 0, 0
	L:add_sink("a", function() a = a + 1 end)
	L:add_sink("b", function() b = b + 1 end)
	L:info(L.SUB.nav, nil, "x")
	L:remove_sink("a")
	L:remove_sink("b")
	T.eq(a, 1)
	T.eq(b, 1)
end)

T.test("a throwing sink is isolated and never breaks the other sinks", function()
	reset(L.INFO)
	local good = 0
	L:add_sink("bad", function() error("sink exploded") end)
	L:add_sink("good", function() good = good + 1 end)
	L:info(L.SUB.nav, nil, "x")
	L:remove_sink("bad")
	L:remove_sink("good")
	T.eq(good, 1)
end)

T.test("a sink that keeps failing is detached so it cannot burn every frame", function()
	reset(L.INFO)
	local calls = 0
	L:add_sink("flaky", function() calls = calls + 1 error("nope") end)
	for _ = 1, 10 do L:info(L.SUB.nav, nil, "x") end
	L:remove_sink("flaky")
	T.truthy(calls <= L.SINK_FAILURE_LIMIT,
		"expected the sink to detach after " .. tostring(L.SINK_FAILURE_LIMIT) .. " failures, got " .. calls)
end)

--== back-compat facade (lua/log.lua) ========================================

T.test("log:info emits the historical unprefixed line", function()
	reset(L.INFO)
	ALB.log:info("hello world")
	T.eq(mock.log_lines()[1], "[Auto Loot Bots] hello world")
end)

T.test("log:warn emits the historical WARN prefix", function()
	reset(L.INFO)
	ALB.log:warn("careful")
	T.eq(mock.log_lines()[1], "[Auto Loot Bots] WARN: careful")
end)

T.test("log:error emits the historical ERROR prefix", function()
	reset(L.INFO)
	ALB.log:error("bad")
	T.eq(mock.log_lines()[1], "[Auto Loot Bots] ERROR: bad")
end)

T.test("log:debug emits the historical DEBUG prefix", function()
	reset(L.DEBUG)
	ALB.log:debug("detail")
	T.eq(mock.log_lines()[1], "[Auto Loot Bots] DEBUG: detail")
end)

T.test("log:c emits the historical category prefix", function()
	reset(L.DEBUG)
	ALB.log:c("sched", "assigned 2 bags")
	T.eq(mock.log_lines()[1], "[Auto Loot Bots] [sched] assigned 2 bags")
end)

T.test("log:debug is suppressed below DEBUG exactly as before", function()
	reset(L.INFO)
	ALB.log:debug("hidden")
	T.eq(#mock.log_lines(), 0)
end)

T.test("the legacy level constants remain on ALB.log for third-party callers", function()
	T.eq(ALB.log.OFF, 0)
	T.eq(ALB.log.ERROR, 1)
	T.eq(ALB.log.WARN, 2)
	T.eq(ALB.log.INFO, 3)
	T.eq(ALB.log.DEBUG, 4)
	T.eq(ALB.log.PREFIX, "[Auto Loot Bots] ")
end)

T.test("log:level still reports the configured threshold", function()
	reset(L.WARN)
	T.eq(ALB.log:level(), L.WARN)
end)

--== hard-off (production) mode ==============================================

T.test("log_level OFF detaches the logger entirely", function()
	reset(L.OFF)
	T.falsy(L.enabled)
	T.falsy(L:on(L.SUB.nav, L.ERROR))
end)

T.test("raising the level from OFF re-enables dispatch", function()
	reset(L.OFF)
	T.falsy(L.enabled)
	reset(L.INFO)
	T.truthy(L.enabled)
	local got = capture()
	L:info(L.SUB.nav, nil, "back")
	T.eq(#got, 1)
end)

--== robustness ==============================================================

T.test("an unknown subsystem id logs rather than crashing", function()
	reset(L.INFO)
	local got = capture()
	L:info("not_registered", nil, "still fine")
	T.eq(#got, 1)
	T.eq(got[1].sub, "not_registered")
end)

T.test("configure() is safe before settings exist", function()
	local saved = ALB.settings
	ALB.settings = nil
	L:configure()
	T.truthy(L.enabled ~= nil)
	ALB.settings = saved
	L:configure()
end)

--============================================================================
-- the formatter must be total
--============================================================================
-- A crash IN the logging layer is the worst possible bug it can have: the layer
-- exists to explain other failures, and it is documented as being unable to
-- influence anything. It shipped one anyway.
--
-- `log.lua`'s own API documentation shows `{ bot = key }` as a legitimate
-- context, and five call sites (navigation, priorities, three in relay) do
-- exactly that with `job.bot_key` -- which is USERDATA in-engine. Every field in
-- the text formatter was coerced with tostring() except `bot`, which went
-- straight into table.concat. In-game that raised
-- "invalid value (userdata) at index 1 in table for 'concat'".
--
-- These tests hold the formatter to accepting anything a call site can pass.

local function record(over)
	local rec = {
		ts = "00:00:00.000", frame = 1, tick = 1, lvl = ALB.logger.WARN,
		lvl_name = "WARN", sub = "nav", msg = "something happened",
		bot = ALB.logger.NONE, ai_state = ALB.logger.NONE,
		task = ALB.logger.NONE, bag = ALB.logger.NONE,
		mission = ALB.logger.NONE,
	}
	for k, v in pairs(over or {}) do rec[k] = v end
	return rec
end

T.test("the text formatter accepts an opaque engine key as the bot", function()
	local key = mock.opaque_key("jimmy")
	local ok, line = pcall(ALB.log_format.text, record({ bot = key }), false)
	T.truthy(ok, "the formatter must never raise: " .. tostring(line))
	T.truthy(line:find("key:jimmy", 1, true), "and must still identify the bot")
end)

T.test("the text formatter accepts opaque keys in every entity field at once", function()
	local ok, line = pcall(ALB.log_format.text, record({
		bot = mock.opaque_key("jimmy"),
		bag = mock.opaque_key("bag7"),
		task = mock.opaque_key("t3"),
		ai_state = mock.opaque_key("deliver"),
	}), false)
	T.truthy(ok, "the formatter must never raise: " .. tostring(line))
	T.truthy(line:find("key:jimmy", 1, true))
	T.truthy(line:find("key:bag7", 1, true))
end)

T.test("the text formatter accepts a table or a number as the bot", function()
	for _, value in ipairs({ 42, { any = "table" }, true }) do
		local ok = pcall(ALB.log_format.text, record({ bot = value }), false)
		T.truthy(ok, "raised on a " .. type(value))
	end
end)

T.test("the JSON formatter accepts opaque engine keys too", function()
	local ok, line = pcall(ALB.log_format.json, record({
		bot = mock.opaque_key("jimmy"), bag = mock.opaque_key("bag7"),
	}))
	T.truthy(ok, "the JSON formatter must never raise: " .. tostring(line))
	T.truthy(line:find("key:jimmy", 1, true))
end)

T.test("a record with no entity fields still formats", function()
	local ok, line = pcall(ALB.log_format.text, record(), false)
	T.truthy(ok)
	T.truthy(line:find("something happened", 1, true))
end)
