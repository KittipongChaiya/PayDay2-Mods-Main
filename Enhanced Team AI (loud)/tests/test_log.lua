-- core/log.lua -- leveled, subsystem-gated logging that is quiet by default.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	local L = mock.load("core/log.lua")
	ns.log = L
	mock.clear_log()
	return L
end

local function lines_matching(pat)
	local n = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find(pat, 1, true) then n = n + 1 end
	end
	return n
end

T.test("errors are reported at the default level", function()
	local L = fresh()
	L:error(L.SUB.gate, "something broke")
	T.eq(lines_matching("something broke"), 1, "an error is never silent")
end)

T.test("debug is silent at the default level", function()
	local L = fresh()
	L:debug(L.SUB.gate, "chatty detail")
	T.eq(lines_matching("chatty detail"), 0, "debug logging is off out of the box")
end)

T.test("raising the level lets debug through", function()
	local L = fresh()
	L:set_level(L.LEVEL.DEBUG)
	L:debug(L.SUB.gate, "chatty detail")
	T.eq(lines_matching("chatty detail"), 1)
end)

T.test("a gated call never formats its message", function()
	local L = fresh()
	-- string.format("%d", "x") raises. At the default level the call must not
	-- reach string.format at all -- that is the whole point of gating first.
	L:debug(L.SUB.gate, "%d", "not a number")
	T.eq(lines_matching("not a number"), 0, "nothing was written")
end)

T.test("a subsystem can be silenced on its own", function()
	local L = fresh()
	L:set_level(L.LEVEL.DEBUG)
	L:set_subsystem(L.SUB.gate, false)
	L:debug(L.SUB.gate, "gate detail")
	L:debug(L.SUB.command, "command detail")
	T.eq(lines_matching("gate detail"), 0, "the silenced subsystem is quiet")
	T.eq(lines_matching("command detail"), 1, "the others are unaffected")
end)

T.test("output carries the mod name, the level and the subsystem", function()
	local L = fresh()
	L:error(L.SUB.patch, "boom")
	local line = mock.log_lines()[1]
	T.truthy(line:find("Enhanced Team AI (loud)", 1, true), "the mod is identifiable in a shared log")
	T.truthy(line:find("ERROR", 1, true), "the level is visible")
	T.truthy(line:find("patch", 1, true), "the subsystem is visible")
end)

T.test("set_level clamps out-of-range input instead of raising", function()
	local L = fresh()
	L:set_level(99)
	T.eq(L:level(), L.LEVEL.TRACE, "above the maximum clamps to the maximum")
	L:set_level(-5)
	T.eq(L:level(), L.LEVEL.OFF, "below zero clamps to off")
	L:set_level("nonsense")
	T.eq(L:level(), L.LEVEL.OFF, "a non-number is treated as off, not an error")
end)

T.test("level OFF silences even errors", function()
	local L = fresh()
	L:set_level(L.LEVEL.OFF)
	L:error(L.SUB.gate, "boom")
	T.eq(lines_matching("boom"), 0, "OFF means off, so a player can fully mute the mod")
end)

T.test("recent records are retained for the in-game report", function()
	local L = fresh()
	L:set_level(L.LEVEL.INFO)
	L:info(L.SUB.gate, "opened")
	L:info(L.SUB.gate, "closed")
	local recent = L:recent()
	T.eq(#recent, 2)
	T.truthy(recent[2].message:find("closed", 1, true))
end)

T.test("the record buffer is bounded", function()
	local L = fresh()
	L:set_level(L.LEVEL.INFO)
	for i = 1, L.RECENT_CAPACITY + 40 do L:info(L.SUB.gate, "line %d", i) end
	T.eq(#L:recent(), L.RECENT_CAPACITY, "an eight-hour heist must not grow the buffer without bound")
	T.truthy(L:recent()[L.RECENT_CAPACITY].message:find(tostring(L.RECENT_CAPACITY + 40), 1, true),
		"the newest record survives, the oldest is dropped")
end)

T.test("an unknown subsystem still logs rather than vanishing", function()
	local L = fresh()
	L:error("not-a-real-subsystem", "boom")
	T.eq(lines_matching("boom"), 1, "a typo in a subsystem name must not silently swallow the message")
end)
