-- Civilian Intelligence :: settings
--
-- SPEC is the single source of truth for defaults, the menu, validation and the
-- settings file. The invariant these tests defend is that a value is NEVER stored
-- outside its documented range, whatever its source -- menu, hand-edited file, or
-- another mod calling set() -- so the appraisal arithmetic downstream never has to
-- defend against nonsense.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
local C = CI.config

local function reset() C.reset() end

--============================================================================
-- the spec itself
--============================================================================

T.test("every spec entry is well formed", function()
	local n = 0
	for key, spec in pairs(C.SPEC) do
		n = n + 1
		T.truthy(type(key) == "string", "keys are strings")
		T.truthy(spec.type == "number" or spec.type == "boolean",
			key .. ": type must be number or boolean (the persistence format has no others)")
		T.neq(spec.default, nil, key .. ": must declare a default")
		if spec.type == "number" then
			T.truthy(type(spec.min) == "number" and type(spec.max) == "number",
				key .. ": a number must declare its range")
			T.lte(spec.min, spec.max, key .. ": the range must not be inverted")
			T.between(spec.default, spec.min, spec.max, key .. ": the default must be in range")
		else
			T.truthy(type(spec.default) == "boolean", key .. ": a boolean default must be boolean")
		end
	end
	T.gte(n, 10, "the mod is expected to expose a real set of knobs")
end)

T.test("the knobs the rest of the mod depends on exist", function()
	-- Named explicitly so removing one is a test failure rather than a silent
	-- behaviour change in a module that reads it.
	for _, key in ipairs({
		"enabled", "profile", "log_level",
		"gain_sight", "gain_gunfire", "gain_distress",
		"half_life_s", "report_threshold",
		"react_delay_max_s", "report_delay_max_s",
		"social_weight", "social_cap",
		"evac_delay_spread_s",
		"compliance_spread", "max_shouts_to_comply",
		"variation", "max_events_per_frame",
	}) do
		T.neq(C.SPEC[key], nil, "SPEC is missing '" .. key .. "'")
	end
end)

T.test("the mod ships enabled, silent, and with a bounded worst case", function()
	reset()
	T.eq(C.get("enabled"), true, "enabled by default -- installing a mod should do something")
	T.eq(C.get("log_level"), 0, "silent by default")
	T.gt(C.get("max_events_per_frame"), 0, "the performance budget is a real ceiling")
end)

--============================================================================
-- reading and writing
--============================================================================

T.test("defaults and snapshot are copies, not live views", function()
	reset()
	local snap = C.snapshot()
	snap.enabled = "corrupted"
	T.eq(C.get("enabled"), true, "mutating a snapshot cannot reach the settings")

	local d = C.defaults()
	d.enabled = "corrupted"
	T.eq(C.defaults().enabled, true, "mutating defaults() cannot reach the spec")
end)

T.test("snapshot carries every spec key, so consumers need no nil checks", function()
	reset()
	local snap = C.snapshot()
	for key in pairs(C.SPEC) do
		T.neq(snap[key], nil, "snapshot is missing '" .. key .. "'")
	end
end)

T.test("a number is clamped into its range rather than rejected", function()
	reset()
	local spec = C.SPEC.react_delay_max_s
	T.truthy(C.set("react_delay_max_s", spec.max + 1000), "an over-range write is accepted")
	T.eq(C.get("react_delay_max_s"), spec.max, "and lands on the ceiling")
	T.truthy(C.set("react_delay_max_s", spec.min - 1000), "an under-range write is accepted")
	T.eq(C.get("react_delay_max_s"), spec.min, "and lands on the floor")
end)

T.test("a value that cannot be made to fit is refused, leaving the old one", function()
	reset()
	local before = C.get("react_delay_max_s")
	T.falsy(C.set("react_delay_max_s", "banana"), "a non-numeric string is refused")
	T.falsy(C.set("react_delay_max_s", 0 / 0), "NaN is refused")
	T.falsy(C.set("react_delay_max_s", math.huge), "infinity is refused")
	T.falsy(C.set("react_delay_max_s", true), "a boolean is refused for a number")
	T.eq(C.get("react_delay_max_s"), before, "and the previous value survives every refusal")
end)

T.test("booleans accept the menu's on/off strings", function()
	reset()
	T.truthy(C.set("enabled", "off"), "'off' is accepted")
	T.eq(C.get("enabled"), false, "and means false")
	T.truthy(C.set("enabled", "on"), "'on' is accepted")
	T.eq(C.get("enabled"), true, "and means true")
	T.falsy(C.set("enabled", 3), "a number is refused for a boolean")
end)

T.test("an unknown key is refused and never stored", function()
	reset()
	T.falsy(C.set("not_a_setting", 1), "an unknown key is refused")
	T.eq(C.get("not_a_setting"), nil, "and reading it yields nil")
	T.falsy(C.set(nil, 1), "a nil key is refused")
	T.eq(C.get(nil), nil, "and reading nil yields nil")
	T.eq(C.snapshot().not_a_setting, nil, "and it never appears in a snapshot")
end)

T.test("writing log_level reaches the logger", function()
	reset()
	C.set("log_level", 4)
	T.eq(CI.log:level(), 4, "the logger follows the setting")
	C.set("log_level", 0)
	T.eq(CI.log:level(), 0, "in both directions")
end)

--============================================================================
-- persistence -- a convenience, never a dependency
--============================================================================

T.test("settings round-trip through a file", function()
	reset()
	C.set("react_delay_max_s", 3.5)
	C.set("enabled", false)
	T.truthy(C.save(), "saving succeeds when SavePath exists")

	reset()
	T.eq(C.get("enabled"), true, "the reset really did restore defaults")

	T.truthy(C.load(), "loading reports that it applied a file")
	T.near(C.get("react_delay_max_s"), 3.5, 1e-6, "the number came back")
	T.eq(C.get("enabled"), false, "and so did the boolean")
end)

T.test("with no SavePath the mod runs on defaults instead of failing", function()
	local saved = _G.SavePath
	_G.SavePath = nil
	reset()
	T.eq(C.save_path(), nil, "there is no path")
	T.falsy(C.save(), "saving reports failure rather than raising")
	T.falsy(C.load(), "loading reports failure rather than raising")
	T.eq(C.get("enabled"), true, "and the mod is still fully functional")
	_G.SavePath = saved
end)

T.test("a corrupt settings file leaves the mod on defaults", function()
	reset()
	local path = C.save_path()

	local fh = assert(io.open(path, "w"))
	fh:write("this is not json at all")
	fh:close()
	T.falsy(C.load(), "a non-object file is rejected")
	T.eq(C.get("enabled"), true, "and defaults survive")

	fh = assert(io.open(path, "w"))
	fh:write("{}")
	fh:close()
	T.falsy(C.load(), "an empty object applies nothing")
	T.eq(C.get("enabled"), true, "and defaults survive")
end)

T.test("a hand-edited file cannot put an out-of-range value into the settings", function()
	reset()
	local path = C.save_path()
	local spec = C.SPEC.react_delay_max_s
	local fh = assert(io.open(path, "w"))
	fh:write(string.format('{"react_delay_max_s":%d,"bogus_key":5,"enabled":false}', spec.max + 9999))
	fh:close()

	T.truthy(C.load(), "the file is applied")
	T.eq(C.get("react_delay_max_s"), spec.max, "the out-of-range value is clamped, not stored raw")
	T.eq(C.get("bogus_key"), nil, "the unknown key is discarded")
	T.eq(C.get("enabled"), false, "and the valid values still applied")
	reset()
end)

T.test("the saved file is stable, so a diff means something", function()
	reset()
	C.save()
	local function read()
		local fh = assert(io.open(C.save_path(), "r"))
		local body = fh:read("*a")
		fh:close()
		return body
	end
	local a = read()
	C.save()
	T.eq(read(), a, "saving the same settings twice produces identical bytes")
end)
