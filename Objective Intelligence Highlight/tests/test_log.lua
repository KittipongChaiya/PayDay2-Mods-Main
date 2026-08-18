-- Objective Intelligence Highlight :: levelled logger

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.clear_log()
	return OIH
end

local function lines_containing(needle)
	local n = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find(needle, 1, true) then n = n + 1 end
	end
	return n
end

T.test("default level keeps a stock install quiet but reports faults", function()
	local OIH = fresh()
	T.eq(OIH.log:level(), OIH.log.WARN, "default level is WARN")
	OIH.log:debug("chatty")
	OIH.log:error("broken")
	T.eq(lines_containing("chatty"), 0, "debug suppressed at WARN")
	T.eq(lines_containing("broken"), 1, "errors always emitted at WARN")
end)

T.test("set_level clamps out-of-range input", function()
	local OIH = fresh()
	OIH.log:set_level(-5)
	T.eq(OIH.log:level(), OIH.log.OFF, "clamped up to OFF")
	OIH.log:set_level(99)
	T.eq(OIH.log:level(), OIH.log.TRACE, "clamped down to TRACE")
end)

T.test("set_level ignores non-numeric input", function()
	local OIH = fresh()
	OIH.log:set_level("not a number")
	T.eq(OIH.log:level(), OIH.log.WARN, "level unchanged by garbage")
end)

T.test("OFF silences even errors", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.OFF)
	OIH.log:error("silenced")
	T.eq(lines_containing("silenced"), 0, "OFF means off")
end)

T.test("enabled() reports the gate without emitting", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.INFO)
	T.truthy(OIH.log:enabled(OIH.log.INFO), "INFO passes at INFO")
	T.falsy(OIH.log:enabled(OIH.log.DEBUG), "DEBUG blocked at INFO")
	T.eq(#mock.log_lines(), 0, "asking the gate emits nothing")
end)

T.test("format arguments are applied", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.TRACE)
	OIH.log:info("saw %d of %s", 3, "targets")
	T.eq(lines_containing("saw 3 of targets"), 1, "format directives expanded")
end)

T.test("a malformed format string degrades instead of raising", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.TRACE)
	OIH.log:info("bad %d directive", "not a number")
	T.eq(lines_containing("bad %d directive"), 1, "raw text emitted on format failure")
end)

T.test("every line carries the mod prefix", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.TRACE)
	OIH.log:info("tagged")
	T.eq(lines_containing(OIH.log.PREFIX), 1, "prefix present")
end)

T.test("a broken log sink cannot break the caller", function()
	local OIH = fresh()
	OIH.log:set_level(OIH.log.TRACE)
	_G.log = function() error("sink exploded") end
	OIH.log:info("survives")
	mock.install_engine()
	T.truthy(true, "reaching here means the sink failure was contained")
end)
