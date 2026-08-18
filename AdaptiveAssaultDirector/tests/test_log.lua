local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load("core/log.lua")
local L = AAD.log

T.test("log: default level info suppresses debug, passes info and warn", function()
	local lines = {}
	L.set_sink(function(s) lines[#lines + 1] = s end)
	L.debug("hidden")
	L.info("shown")
	L.warn("also shown")
	T.eq(#lines, 2)
	T.truthy(lines[1]:find("shown", 1, true))
	T.truthy(lines[1]:find("[AAD:info]", 1, true), "line carries the level tag")
end)

T.test("log: level off silences everything", function()
	local lines = {}
	L.set_sink(function(s) lines[#lines + 1] = s end)
	L.set_level("off")
	L.warn("nope")
	T.eq(#lines, 0)
	L.set_level("info")
end)

T.test("log: level debug passes everything", function()
	local lines = {}
	L.set_sink(function(s) lines[#lines + 1] = s end)
	L.set_level("debug")
	L.debug("now visible")
	T.eq(#lines, 1)
	L.set_level("info")
end)
