-- core/config.lua -- the settings schema, its validation, and persistence.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(save_path)
	mock.install_engine({ save_path = save_path })
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	return mock.load("core/config.lua")
end

local function tmp_dir()
	local base = _G.__ETAL_SAVEPATH or (_G.__ETAL_ROOT .. "/tests/tmp/")
	return base
end

T.test("every key in the schema has a default of the declared type", function()
	local C = fresh()
	for key, spec in pairs(C.SCHEMA) do
		T.truthy(spec.type, key .. " declares no type")
		T.eq(type(spec.default), spec.type == "enum" and "string" or spec.type,
			key .. " default does not match its declared type")
	end
end)

T.test("numeric keys declare a range and their default sits inside it", function()
	local C = fresh()
	for key, spec in pairs(C.SCHEMA) do
		if spec.type == "number" then
			T.truthy(spec.min and spec.max, key .. " is numeric but declares no range")
			T.truthy(spec.default >= spec.min and spec.default <= spec.max,
				key .. " default is outside its own range")
		end
	end
end)

T.test("enum keys declare their permitted values and default to one of them", function()
	local C = fresh()
	for key, spec in pairs(C.SCHEMA) do
		if spec.type == "enum" then
			T.truthy(spec.values and #spec.values > 0, key .. " is an enum with no values")
			local found = false
			for _, v in ipairs(spec.values) do if v == spec.default then found = true end end
			T.truthy(found, key .. " default is not one of its permitted values")
		end
	end
end)

T.test("the mod ships enabled with debug logging off", function()
	local C = fresh()
	T.eq(C:get("enabled"), true, "it should work out of the box")
	T.eq(C:get("log_level"), 1, "errors only until the player asks for more")
end)

T.test("get returns the default for a key that was never set", function()
	local C = fresh()
	T.eq(C:get("tick_interval"), C.SCHEMA.tick_interval.default)
end)

T.test("get on an unknown key returns nil rather than raising", function()
	local C = fresh()
	T.eq(C:get("no_such_setting"), nil)
end)

T.test("set clamps a numeric value into range and reports what was applied", function()
	local C = fresh()
	local applied = C:set("budget_ms", 999)
	T.eq(applied, C.SCHEMA.budget_ms.max, "an absurd budget clamps to the ceiling")
	T.eq(C:get("budget_ms"), C.SCHEMA.budget_ms.max)
	C:set("budget_ms", -1)
	T.eq(C:get("budget_ms"), C.SCHEMA.budget_ms.min)
end)

T.test("set rejects a value of the wrong type and keeps the previous one", function()
	local C = fresh()
	C:set("tick_interval", 0.5)
	C:set("tick_interval", "fast")
	T.eq(C:get("tick_interval"), 0.5, "a bad write must not corrupt a good setting")
end)

T.test("set rejects an enum value outside the permitted list", function()
	local C = fresh()
	local before = C:get("profile")
	C:set("profile", "godmode")
	T.eq(C:get("profile"), before, "an unknown profile name is refused")
end)

T.test("set on an unknown key is ignored and does not create one", function()
	local C = fresh()
	C:set("no_such_setting", 1)
	T.eq(C:get("no_such_setting"), nil)
end)

T.test("booleans coerce nothing -- only true and false are accepted", function()
	local C = fresh()
	C:set("targeting", false)
	C:set("targeting", 1)
	T.eq(C:get("targeting"), false, "a number is not a boolean")
end)

T.test("reset restores every default", function()
	local C = fresh()
	C:set("budget_ms", C.SCHEMA.budget_ms.max)
	C:set("targeting", false)
	C:reset()
	T.eq(C:get("budget_ms"), C.SCHEMA.budget_ms.default)
	T.eq(C:get("targeting"), C.SCHEMA.targeting.default)
end)

T.test("settings survive a save and load round trip", function()
	local dir = tmp_dir()
	local C = fresh(dir)
	C:set("budget_ms", 2)
	C:set("targeting", false)
	C:set("profile", "tactical")
	T.truthy(C:save(), "save reports success")

	local C2 = fresh(dir)
	T.truthy(C2:load(), "load reports success")
	T.eq(C2:get("budget_ms"), 2)
	T.eq(C2:get("targeting"), false)
	T.eq(C2:get("profile"), "tactical")
end)

T.test("loading with no save file present leaves the defaults intact", function()
	local C = fresh(tmp_dir() .. "definitely_not_here/")
	T.falsy(C:load(), "load reports that there was nothing to read")
	T.eq(C:get("budget_ms"), C.SCHEMA.budget_ms.default)
end)

T.test("a corrupt save file is discarded rather than crashing the mod", function()
	local dir = tmp_dir()
	local C = fresh(dir)
	local fh = io.open(dir .. C.SAVE_FILE, "w")
	fh:write("this is not a settings file\n\0\0garbage\n")
	fh:close()

	local C2 = fresh(dir)
	C2:load()
	T.eq(C2:get("budget_ms"), C2.SCHEMA.budget_ms.default, "defaults survive a corrupt file")
end)

T.test("a saved value that is later out of range is clamped on load", function()
	local dir = tmp_dir()
	local C = fresh(dir)
	local fh = io.open(dir .. C.SAVE_FILE, "w")
	fh:write("budget_ms\tnumber\t9999\n")
	fh:close()

	local C2 = fresh(dir)
	C2:load()
	T.eq(C2:get("budget_ms"), C2.SCHEMA.budget_ms.max,
		"a settings file from a future version must not push a value out of range")
end)

T.test("an unknown key in the save file is ignored", function()
	local dir = tmp_dir()
	local C = fresh(dir)
	local fh = io.open(dir .. C.SAVE_FILE, "w")
	fh:write("removed_setting\tnumber\t5\nbudget_ms\tnumber\t2\n")
	fh:close()

	local C2 = fresh(dir)
	C2:load()
	T.eq(C2:get("budget_ms"), 2, "the keys that still exist still load")
	T.eq(C2:get("removed_setting"), nil, "the retired key is not resurrected")
end)

T.test("changing a setting publishes a change event", function()
	local C = fresh()
	local ns = _G.EnhancedTeamAILoud
	local seen_key, seen_value
	ns.events:subscribe("config_changed", "test", function(key, value)
		seen_key, seen_value = key, value
	end)
	C:set("targeting", false)
	T.eq(seen_key, "targeting")
	T.eq(seen_value, false)
end)

T.test("setting a value to what it already is publishes nothing", function()
	local C = fresh()
	local ns = _G.EnhancedTeamAILoud
	local hits = 0
	ns.events:subscribe("config_changed", "test", function() hits = hits + 1 end)
	C:set("targeting", C:get("targeting"))
	T.eq(hits, 0, "a no-op write should not churn every listener")
end)

T.test("saving to a directory that does not exist fails without raising", function()
	local C = fresh(tmp_dir() .. "no_such_directory_here/")
	local ok, result = pcall(function() return C:save() end)
	T.truthy(ok, "save raised: " .. tostring(result))
	T.falsy(result, "and it reports that nothing was written")
end)

T.test("a failed save leaves the settings intact in memory", function()
	local C = fresh(tmp_dir() .. "no_such_directory_here/")
	C:set("budget_ms", 2)
	C:save()
	T.eq(C:get("budget_ms"), 2, "the mod keeps working on what it has")
end)
