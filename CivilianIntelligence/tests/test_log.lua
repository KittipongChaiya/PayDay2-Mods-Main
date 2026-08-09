-- Civilian Intelligence :: leveled logger
--
-- The logger is called from hook bodies running inside civilian AI, which makes it
-- one of the few places where a trivial mistake -- a format string that does not
-- match its arguments -- would raise an exception in engine code. So it must be
-- impossible to make it throw, and it must cost nothing at all when switched off,
-- which is its default.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
mock.load("log.lua")
local L = CI.log

local function last_line()
	local lines = mock.log_lines()
	return lines[#lines]
end

T.test("logging is off by default -- a shipped mod is silent", function()
	mock.clear_log()
	L:set_level(0)
	L:error("nope")
	L:warn("nope")
	L:info("nope")
	L:debug("nope")
	T.eq(#mock.log_lines(), 0, "nothing reaches the engine sink at level 0")
end)

T.test("each level admits itself and everything more severe", function()
	mock.clear_log()
	L:set_level(2) -- error, warn
	L:error("a")
	L:warn("b")
	L:info("c")
	L:debug("d")
	T.eq(#mock.log_lines(), 2, "only error and warn are emitted at level 2")
end)

T.test("the most verbose level admits everything", function()
	mock.clear_log()
	L:set_level(4)
	L:error("a")
	L:warn("b")
	L:info("c")
	L:debug("d")
	T.eq(#mock.log_lines(), 4, "all four levels are emitted")
end)

T.test("every line is tagged so it is findable in a mixed BLT log", function()
	mock.clear_log()
	L:set_level(4)
	L:info("hello")
	T.truthy(last_line():find("Civilian Intelligence", 1, true) or last_line():find("[CI]", 1, true),
		"the line carries the mod's tag: " .. tostring(last_line()))
end)

T.test("arguments are formatted into the message", function()
	mock.clear_log()
	L:set_level(4)
	L:info("saw %d civilians at %.1f", 3, 2.5)
	T.truthy(last_line():find("saw 3 civilians at 2.5", 1, true),
		"the format was applied: " .. tostring(last_line()))
end)

T.test("a format string that does not match its arguments cannot throw", function()
	-- This is the failure that matters: it would raise inside a civilian's detection
	-- pass. The message must degrade, never propagate.
	mock.clear_log()
	L:set_level(4)
	L:info("expects a number: %d", "not a number")
	L:info("expects an argument: %s")
	L:info(nil)
	L:info({})
	T.gte(#mock.log_lines(), 1, "something was still written rather than nothing at all")
end)

T.test("set_level clamps rather than trusting its caller", function()
	L:set_level(-5)
	T.eq(L:level(), 0, "below the floor clamps to off")
	L:set_level(99)
	T.eq(L:level(), 4, "above the ceiling clamps to the most verbose level")
	L:set_level("banana")
	T.eq(L:level(), 0, "an unusable value falls back to off")
	L:set_level(0)
end)

T.test("the logger survives the engine sink being absent", function()
	-- log() is a game global. During early load, or under a test harness that has
	-- not installed it, it simply is not there.
	local saved = _G.log
	_G.log = nil
	L:set_level(4)
	L:info("into the void")
	_G.log = saved
	L:set_level(0)
end)
