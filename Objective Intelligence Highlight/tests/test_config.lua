-- Objective Intelligence Highlight :: configuration schema, validation, persistence

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.clear_log()
	return OIH
end

T.test("every setting starts at its declared default", function()
	local OIH = fresh()
	for key, spec in pairs(OIH.config.SCHEMA) do
		if spec.type == "color" then
			local r, g, b = OIH.config:get_color(key)
			T.eq(r, spec.default[1], key .. " r")
			T.eq(g, spec.default[2], key .. " g")
			T.eq(b, spec.default[3], key .. " b")
		else
			T.eq(OIH.config:get(key), spec.default, key .. " default")
		end
	end
end)

T.test("spoiler and completed switches default to off", function()
	local OIH = fresh()
	T.falsy(OIH.config:get("reveal_unexposed"), "unexposed targets stay hidden by default")
	T.falsy(OIH.config:get("show_completed"), "completed targets stay hidden by default")
end)

T.test("every category has a colour setting and a governing toggle", function()
	local OIH = fresh()
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local color_key = OIH.config.CATEGORY_COLOR_KEY[category]
		T.truthy(color_key, category .. " has a colour key")
		T.truthy(OIH.config.SCHEMA[color_key], category .. " colour key exists in the schema")
		local toggle = OIH.config.CATEGORY_TOGGLE_KEY[category]
		T.truthy(toggle, category .. " has a toggle key")
		T.truthy(OIH.config.SCHEMA[toggle], category .. " toggle exists in the schema")
	end
end)

T.test("booleans accept the menu's on/off strings", function()
	local OIH = fresh()
	OIH.config:set("enabled", "off")
	T.falsy(OIH.config:get("enabled"), "'off' stores false")
	OIH.config:set("enabled", "on")
	T.truthy(OIH.config:get("enabled"), "'on' stores true")
end)

T.test("numbers are clamped and stepped", function()
	local OIH = fresh()
	OIH.config:set("waypoint_limit", 999)
	T.eq(OIH.config:get("waypoint_limit"), 32, "clamped to max")
	OIH.config:set("waypoint_limit", -4)
	T.eq(OIH.config:get("waypoint_limit"), 0, "clamped to min")
	OIH.config:set("waypoint_limit", 5.7)
	T.eq(OIH.config:get("waypoint_limit"), 6, "rounded to the step")
end)

T.test("colour channels are clamped into 0..1", function()
	local OIH = fresh()
	OIH.config:set("color_primary", { 5, -2, 0.5 })
	local r, g, b = OIH.config:get_color("color_primary")
	T.eq(r, 1, "over-range channel clamped down")
	T.eq(g, 0, "under-range channel clamped up")
	T.eq(b, 0.5, "in-range channel preserved")
end)

T.test("colours parse from the persisted string form", function()
	local OIH = fresh()
	OIH.config:set("color_escape", "0.25,0.5,0.75")
	local r, g, b = OIH.config:get_color("color_escape")
	T.near(r, 0.25, 1e-6, "r parsed")
	T.near(g, 0.5, 1e-6, "g parsed")
	T.near(b, 0.75, 1e-6, "b parsed")
end)

T.test("invalid values are rejected, leaving the previous value intact", function()
	local OIH = fresh()
	OIH.config:set("waypoint_limit", 4)
	T.falsy(OIH.config:set("waypoint_limit", "not a number"), "rejected")
	T.eq(OIH.config:get("waypoint_limit"), 4, "previous value kept")
	T.falsy(OIH.config:set("color_primary", "nope"), "malformed colour rejected")
	T.falsy(OIH.config:set("no_such_setting", 1), "unknown key rejected")
end)

T.test("set reports whether the stored value actually changed", function()
	local OIH = fresh()
	T.truthy(OIH.config:set("enabled", false), "first change reported")
	T.falsy(OIH.config:set("enabled", false), "no-op reports no change")
	T.truthy(OIH.config:set("color_primary", { 0.1, 0.2, 0.3 }), "colour change reported")
	T.falsy(OIH.config:set("color_primary", { 0.1, 0.2, 0.3 }), "identical colour reports no change")
end)

T.test("changing log_level drives the logger", function()
	local OIH = fresh()
	OIH.config:set("log_level", 5)
	T.eq(OIH.log:level(), OIH.log.TRACE, "logger followed the setting")
end)

T.test("listeners fire on change and a failing listener is contained", function()
	local OIH = fresh()
	local seen = {}
	OIH.config:on_change("test", function(key) seen[#seen + 1] = key end)
	OIH.config:on_change("broken", function() error("listener exploded") end)
	OIH.config:set("enabled", false)
	T.eq(#seen, 1, "listener fired once")
	T.eq(seen[1], "enabled", "listener received the key")
	OIH.config:set("enabled", false)
	T.eq(#seen, 1, "no-op does not notify")
end)

T.test("reset notifies, so a live re-apply is triggered", function()
	local OIH = fresh()
	local seen = 0
	OIH.config:set("waypoint_limit", 20)
	OIH.config:on_change("test", function() seen = seen + 1 end)

	OIH.config:reset()
	T.eq(OIH.config:get("waypoint_limit"), OIH.config.SCHEMA.waypoint_limit.default, "values reset")
	T.eq(seen, 1, "listeners told, so highlights re-apply rather than keeping the old colours")
end)

T.test("loading defaults silently, because there is nothing live to re-apply yet", function()
	local OIH = fresh()
	local seen = 0
	OIH.config:on_change("test", function() seen = seen + 1 end)
	OIH.config:reset(false)
	T.eq(seen, 0, "explicit silent reset")
end)

T.test("settings round-trip through save and load", function()
	local OIH = fresh()
	OIH.config:set("enabled", false)
	OIH.config:set("waypoint_limit", 12)
	OIH.config:set("color_optional", { 0.2, 0.4, 0.6 })
	T.truthy(OIH.config:save(), "save succeeded")

	OIH.config:reset()
	T.truthy(OIH.config:get("enabled"), "reset restored the default")

	T.truthy(OIH.config:load(), "load succeeded")
	T.falsy(OIH.config:get("enabled"), "boolean restored")
	T.eq(OIH.config:get("waypoint_limit"), 12, "number restored")
	local r, g, b = OIH.config:get_color("color_optional")
	T.near(r, 0.2, 1e-3, "colour r restored")
	T.near(g, 0.4, 1e-3, "colour g restored")
	T.near(b, 0.6, 1e-3, "colour b restored")
end)

T.test("a missing settings file leaves defaults in place", function()
	local OIH = fresh()
	_G.SavePath = (_G.__OIH_ROOT or ".") .. "/tests/tmp/definitely-absent/"
	T.falsy(OIH.config:load(), "load reports the file was not read")
	T.truthy(OIH.config:get("enabled"), "defaults intact")
	mock.install_engine()
end)

T.test("unknown and malformed lines in the settings file are skipped", function()
	local OIH = fresh()
	local path = OIH.config:path()
	local f = assert(io.open(path, "w"))
	f:write("# comment\n")
	f:write("\n")
	f:write("garbage line without separator\n")
	f:write("from_the_future=1\n")
	f:write("waypoint_limit=9\n")
	f:close()

	T.truthy(OIH.config:load(), "load completed despite the noise")
	T.eq(OIH.config:get("waypoint_limit"), 9, "valid line applied")
	T.truthy(OIH.config:get("enabled"), "unrelated settings still default")
	os.remove(path)
end)

T.test("a settings file with a bad value keeps that setting at its default", function()
	local OIH = fresh()
	local path = OIH.config:path()
	local f = assert(io.open(path, "w"))
	f:write("waypoint_limit=not-a-number\n")
	f:write("enabled=false\n")
	f:close()

	OIH.config:load()
	T.eq(OIH.config:get("waypoint_limit"), OIH.config.SCHEMA.waypoint_limit.default, "bad value ignored")
	T.falsy(OIH.config:get("enabled"), "good value in the same file still applied")
	os.remove(path)
end)

T.test("save failure is contained", function()
	local OIH = fresh()
	_G.SavePath = "/this/path/does/not/exist/at/all/"
	T.falsy(OIH.config:save(), "save reported failure rather than raising")
	mock.install_engine()
end)
