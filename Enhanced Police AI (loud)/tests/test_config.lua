-- Enhanced Police AI :: settings
--
-- Settings come from a file the user can hand-edit and a menu that can hand back
-- anything, so the spec is the boundary: a value that is not valid for its key
-- must be rejected and the previous value kept, never written through.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	local C = _G.EnhancedPoliceAI.config
	C.reset()
	return C
end

T.test("the default preset is tactical, not a restrained one", function()
	local C = fresh()
	T.eq(C.get("preset"), "tactical",
		"the mod ships tactically capable out of the box")
	T.truthy(C.get("enabled"), "and enabled")
end)

T.test("every tactical subsystem is on by default", function()
	local C = fresh()
	for _, key in ipairs({
		"coordination", "suppression", "breaching", "regroup", "pacing",
	}) do
		T.truthy(C.get(key), key .. " is on out of the box")
	end
end)

T.test("every spec key has a default, a type and a description key", function()
	local C = fresh()
	for key, entry in pairs(C.spec) do
		T.neq(entry.default, nil, key .. " declares a default")
		T.truthy(entry.kind, key .. " declares a kind")
		T.truthy(entry.desc_id, key .. " declares a localization id")
	end
end)

T.test("set validates by kind and keeps the old value on a bad input", function()
	local C = fresh()

	T.eq(C.set("aggression", 0.5), 0.5)
	T.eq(C.set("aggression", "not a number"), 0.5, "a bad number is rejected")
	T.eq(C.get("aggression"), 0.5, "and the previous value is kept")

	T.eq(C.set("coordination", false), false)
	T.eq(C.set("coordination", "yes"), false, "a non-boolean is rejected")

	T.eq(C.set("preset", "relentless"), "relentless")
	T.eq(C.set("preset", "invented"), "relentless", "an unknown enum value is rejected")
end)

T.test("numbers clamp to their declared range instead of being rejected", function()
	local C = fresh()
	T.eq(C.set("aggression", 5), 1, "above the range clamps to the maximum")
	T.eq(C.set("aggression", -5), 0, "below the range clamps to the minimum")
end)

T.test("an unknown key is refused", function()
	local C = fresh()
	T.eq(C.set("no_such_setting", 1), nil)
	T.eq(C.get("no_such_setting"), nil)
end)

T.test("presets differ in tactical intensity, and relentless is the most aggressive", function()
	local C = fresh()

	C.apply_preset("restrained")
	local restrained = C.get("aggression")

	C.apply_preset("tactical")
	local tactical = C.get("aggression")

	C.apply_preset("relentless")
	local relentless = C.get("aggression")

	T.lt(restrained, tactical, "restrained is calmer than the default")
	T.lt(tactical, relentless, "relentless is more aggressive than the default")
end)

T.test("changing a tunable by hand moves the preset to custom", function()
	local C = fresh()
	T.eq(C.get("preset"), "tactical")
	C.set("aggression", 0.123)
	T.eq(C.get("preset"), "custom", "a hand-edited tunable is no longer a named preset")
end)

T.test("toggling a subsystem does not disturb the preset", function()
	local C = fresh()
	C.set("suppression", false)
	T.eq(C.get("preset"), "tactical", "a subsystem toggle is orthogonal to intensity")
	T.falsy(C.get("suppression"))
end)

T.test("settings round-trip through save and load", function()
	local C = fresh()
	C.set("aggression", 0.77)
	C.set("pacing", false)
	C.set("log_level", "debug")
	T.truthy(C.save(), "save reports success")

	C.reset()
	T.neq(C.get("aggression"), 0.77, "reset really cleared it")

	C.load()
	T.eq(C.get("aggression"), 0.77)
	T.falsy(C.get("pacing"))
	T.eq(C.get("log_level"), "debug")
end)

T.test("load survives a corrupt settings file and keeps the defaults", function()
	local C = fresh()
	local fh = io.open(C.save_file(), "w")
	fh:write("this is not a settings file {{{")
	fh:close()

	local ok = C.load()

	T.falsy(ok, "load reports it could not use the file")
	T.eq(C.get("aggression"), C.spec.aggression.default, "defaults are intact")
	T.eq(C.get("preset"), "tactical")
end)

T.test("load ignores unknown and mistyped keys in the file", function()
	local C = fresh()
	local fh = io.open(C.save_file(), "w")
	fh:write('{"aggression":0.6,"from_a_future_version":42,"pacing":"maybe"}')
	fh:close()

	C.load()

	T.eq(C.get("aggression"), 0.6, "the valid key is taken")
	T.eq(C.get("no_such"), nil, "the unknown key is not adopted")
	T.eq(C.get("pacing"), C.spec.pacing.default, "the mistyped key keeps its default")
end)

T.test("log level is applied to the logger, not just stored", function()
	local C = fresh()
	local L = _G.EnhancedPoliceAI.log
	C.set("log_level", "debug")
	T.eq(L.level, L.LEVEL.debug, "setting the level reaches the logger")
	C.set("log_level", "off")
	T.eq(L.level, L.LEVEL.off)
end)

T.test("the master switch reports the mod off without discarding settings", function()
	local C = fresh()
	C.set("aggression", 0.9)
	C.set("enabled", false)
	T.falsy(C.get("enabled"))
	T.eq(C.get("aggression"), 0.9, "settings survive being switched off")
end)
