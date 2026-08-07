-- Stacker And Collector :: logger

local mock = _G.__SNC_mock
local T = _G.__SNC_T

local function fresh()
	local SNC = mock.fresh(mock.tweak_data())
	local lines = {}

	SNC.log.sink = function(line)
		lines[#lines + 1] = line
	end

	return SNC, lines
end

T.test("silent by default", function()
	local SNC, lines = fresh()

	SNC.log:info("hello")
	SNC.log:error("boom")
	T.eq(#lines, 0, "nothing is written at level OFF")
end)

T.test("levels gate output", function()
	local SNC, lines = fresh()

	SNC.log:set_level(SNC.log.WARN)
	SNC.log:error("a")
	SNC.log:warn("b")
	SNC.log:info("c")
	SNC.log:debug("d")
	T.eq(#lines, 2, "only error and warning pass at WARN")
end)

T.test("level is clamped to the defined range", function()
	local SNC = fresh()

	SNC.log:set_level(99)
	T.eq(SNC.log:level(), SNC.log.DEBUG)
	SNC.log:set_level(-5)
	T.eq(SNC.log:level(), SNC.log.OFF)
	SNC.log:set_level("nonsense")
	T.eq(SNC.log:level(), SNC.log.OFF, "a non-number leaves the level alone")
end)

T.test("output carries the mod prefix and the level tag", function()
	local SNC, lines = fresh()

	SNC.log:set_level(SNC.log.DEBUG)
	SNC.log:warn("careful")
	T.eq(lines[1], "[Stacker And Collector] WARN: careful")
end)

T.test("format arguments are applied", function()
	local SNC, lines = fresh()

	SNC.log:set_level(SNC.log.INFO)
	SNC.log:info("patched %d of %s", 7, "them")
	T.eq(lines[1], "[Stacker And Collector] patched 7 of them")
end)

T.test("a bad format string cannot raise", function()
	local SNC, lines = fresh()

	SNC.log:set_level(SNC.log.INFO)
	SNC.log:info("%d items", "not a number")
	T.eq(#lines, 1, "the call still produces a line")
end)
