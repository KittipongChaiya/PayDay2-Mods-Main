-- Stacker And Collector :: settings

local mock = _G.__SNC_mock
local T = _G.__SNC_T

local function fresh()
	return mock.fresh(mock.tweak_data())
end

T.test("defaults come from the spec", function()
	local SNC = fresh()

	T.eq(SNC.config:get("enabled"), true)
	T.eq(SNC.config:get("stack_cap"), 100)
	T.eq(SNC.config:get("respect_pickup_groups"), true)
	T.eq(SNC.config:get("include_cable_ties"), false)
	T.eq(SNC.config:get("transfer_full_stack"), false)
	T.eq(SNC.config:get("log_level"), 0)
end)

T.test("unknown keys are rejected", function()
	local SNC = fresh()

	T.falsy(SNC.config:set("no_such_setting", 5))
	T.nil_(SNC.config:get("no_such_setting"))
end)

T.test("numeric settings are clamped to their range", function()
	local SNC = fresh()

	SNC.config:set("stack_cap", 1000000)
	T.eq(SNC.config:get("stack_cap"), 9999, "clamped to max")
	SNC.config:set("stack_cap", 0)
	T.eq(SNC.config:get("stack_cap"), 2, "clamped to min")
end)

T.test("numeric settings reject non-numbers", function()
	local SNC = fresh()

	SNC.config:set("stack_cap", "banana")
	T.eq(SNC.config:get("stack_cap"), 100, "left at the default")
end)

T.test("numeric settings accept numeric strings from the menu", function()
	local SNC = fresh()

	SNC.config:set("stack_cap", "250")
	T.eq(SNC.config:get("stack_cap"), 250)
end)

T.test("fractional values are floored", function()
	local SNC = fresh()

	SNC.config:set("stack_cap", 12.9)
	T.eq(SNC.config:get("stack_cap"), 12)
end)

T.test("boolean settings reject non-booleans", function()
	local SNC = fresh()

	SNC.config:set("enabled", "on")
	T.eq(SNC.config:get("enabled"), true, "unchanged by a string")
	SNC.config:set("enabled", false)
	T.eq(SNC.config:get("enabled"), false)
end)

T.test("setting an unchanged value is a no-op", function()
	local SNC = fresh()

	T.falsy(SNC.config:set("stack_cap", 100), "same value reports no change")
end)

T.test("log level changes drive the logger", function()
	local SNC = fresh()

	SNC.config:set("log_level", 4)
	T.eq(SNC.log:level(), SNC.log.DEBUG)
end)

T.test("settings survive a save/load round trip", function()
	local SNC = fresh()

	SNC.config:set("stack_cap", 321)
	SNC.config:set("include_cable_ties", true)

	local reloaded = fresh()

	reloaded.config:load()
	T.eq(reloaded.config:get("stack_cap"), 321)
	T.eq(reloaded.config:get("include_cable_ties"), true)
end)

T.test("a corrupt settings file is survived", function()
	local SNC = fresh()
	local path = (_G.SavePath or "") .. "stacker_and_collector.txt"
	local file = io.open(path, "w")

	T.truthy(file, "could not open the settings file for the test")
	file:write("this is not lua {{{")
	file:close()
	SNC.config:load()
	T.eq(SNC.config:get("stack_cap"), 100, "falls back to defaults")

	-- Leave a clean file behind for any later test.
	SNC.config:save()
end)

T.test("an out-of-range value in the settings file is sanitized on load", function()
	local SNC = fresh()
	local path = (_G.SavePath or "") .. "stacker_and_collector.txt"
	local file = io.open(path, "w")

	file:write("return { stack_cap = 50000, enabled = true }")
	file:close()
	SNC.config:load()
	T.eq(SNC.config:get("stack_cap"), 9999)

	SNC.config:save()
end)
