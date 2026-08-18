-- Enhanced Stealth AI -- menu <-> settings binding.
--
-- SuperBLT's contract (MenuHelper.lua, inside the MenuManagerPopulateCustomMenus
-- closure) is exactly this:
--
--     local value = item.default_value
--     if data_table and data_table[item.value] ~= nil then
--         value = data_table[item.value]
--     end
--
-- so an item's "value" is the KEY to read from the data table and "default_value"
-- is the literal fallback -- not the other way round. The menu file shipped with
-- the literal in "value" and no "default_value" at all, so data_table[1] /
-- data_table[true] never matched and every option was built with nil.
--
-- That reads as "my settings disappeared" because PAYDAY 2 re-execs the whole Lua
-- state on each setup change (coresetup.lua:490 -- only Global survives), so the
-- mod is reloaded and the menu repopulated on every lobby<->heist transition.
--
-- It also corrupts the saved file, because the menu is the WRITE path: touching an
-- option that was built with nil sends that value straight back through Config:set.
--
-- The loop is reproduced verbatim below; a paraphrase of it is what let the
-- previous suite stay green.

return function(T, M, ESAI)
	local root = _G.ESAI_TEST_ROOT or "./"
	local J = dofile(root .. "tests/support/json.lua")

	local Config = ESAI.Config
	local Profiles = ESAI.Profiles
	local Log = ESAI.Log

	local VALUED = {
		toggle = true,
		slider = true,
		multiple_choice = true
	}

	local fh = io.open(root .. "menu/enhanced_stealth_ai.json", "r")

	T.ok(fh ~= nil, "menu/enhanced_stealth_ai.json is readable")

	if not fh then
		return
	end

	local raw = fh:read("*all")

	fh:close()

	local menu = J.decode(raw)

	T.ok(type(menu.items) == "table", "the menu declares an items array")

	-- Guard the decoder itself: one that quietly returned nil would make every
	-- assertion below vacuous.
	local probe = J.decode('{"a":1,"b":[true,false],"c":"x","d":0.25}')

	T.eq(probe.a, 1, "json decoder reads numbers")
	T.eq(probe.b[1], true, "json decoder reads true")
	T.eq(probe.b[2], false, "json decoder reads false")
	T.eq(probe.c, "x", "json decoder reads strings")
	T.eq(probe.d, 0.25, "json decoder reads floats")

	local function valued_items()
		local out = {}

		for _, item in ipairs(menu.items or {}) do
			if VALUED[item.type] then
				table.insert(out, item)
			end
		end

		return out
	end

	-- SuperBLT's own resolution step, transcribed.
	local function blt_resolve(item, data_table)
		local value = item.default_value

		if data_table and data_table[item.value] ~= nil then
			value = data_table[item.value]
		end

		return value
	end

	-- What the menu should show for a setting, computed independently of
	-- Config:menu_view so the two can disagree.
	local function expected(key)
		if key == "profile" then
			for i, pid in ipairs(Profiles.ORDER) do
				if pid == Config:get("profile") then
					return i
				end
			end

			return nil
		end

		if key == "log_level" then
			local lvl = Log.LEVELS[Config:get("log_level")]

			return lvl and lvl + 1 or nil
		end

		return Config:get(key)
	end

	-- -----------------------------------------------------------------------
	-- Entry points parse
	-- -----------------------------------------------------------------------
	-- run.lua dofile()s the four AI hooks but never lua/menu.lua, which needs the
	-- Hooks global to execute -- so nothing had ever parsed the one file this suite
	-- exists to defend. A syntax error there is not survivable the way a bad module
	-- is: SuperBLT logs it and the options menu is simply absent. Parsed, not run.

	local manifest = io.open(root .. "mod.txt", "r")

	T.ok(manifest ~= nil, "mod.txt is readable")

	if manifest then
		local body = manifest:read("*all")

		manifest:close()

		local count = 0

		for path in string.gmatch(body, '"script_path"%s*:%s*"([^"]+)"') do
			count = count + 1

			local chunk, err = loadfile(root .. path)

			T.ok(chunk ~= nil, string.format("entry point '%s' parses (%s)", path, tostring(err)))
		end

		T.ok(count > 0, "mod.txt declares at least one hook script")
	end

	-- -----------------------------------------------------------------------
	-- Schema
	-- -----------------------------------------------------------------------

	T.ok(#valued_items() > 0, "the menu has at least one item carrying a setting")

	for _, item in ipairs(valued_items()) do
		local id = tostring(item.id)

		T.eq(type(item.value), "string",
			string.format("item '%s': 'value' must be the data-table KEY, not the literal default", id))

		T.ok(Config.SCHEMA[item.value] ~= nil,
			string.format("item '%s': 'value' names '%s', which is not in the config schema",
				id, tostring(item.value)))

		T.eq(item.value, item.id,
			string.format("item '%s': 'value' should name the item's own setting", id))

		T.ok(item.default_value ~= nil,
			string.format("item '%s': no 'default_value', so SuperBLT falls back to nil", id))
	end

	-- Every setting in the schema should be reachable from the menu, or it can only
	-- ever be changed by hand-editing the cfg.
	local in_menu = {}

	for _, item in ipairs(valued_items()) do
		in_menu[item.value] = true
	end

	for key in pairs(Config.SCHEMA) do
		T.ok(in_menu[key] == true, "setting '" .. key .. "' has no menu item")
	end

	-- -----------------------------------------------------------------------
	-- Resolution
	-- -----------------------------------------------------------------------

	Config:load()

	local view = Config:menu_view()

	for _, item in ipairs(valued_items()) do
		local resolved = blt_resolve(item, view)

		T.ok(resolved ~= nil,
			string.format("item '%s' resolves to nil -- the menu is built with no value at all",
				tostring(item.id)))

		T.eq(resolved, expected(item.value),
			string.format("item '%s' does not resolve to its current setting", tostring(item.id)))
	end

	-- A divider carries no id or value, and SuperBLT reads item.value for every item
	-- before it branches on type -- so the view is indexed with nil. The view is a
	-- metatable, so that reaches __index; a raise there would kill the whole menu.
	local absent = nil
	local ok_nil = pcall(function()
		return view[absent]
	end)

	T.ok(ok_nil, "indexing the menu view with nil does not raise")

	local ok_unknown, unknown = pcall(function()
		return view.not_a_setting
	end)

	T.ok(ok_unknown, "indexing the menu view with an unknown key does not raise")
	T.eq(unknown, nil, "an unknown key yields nil, so SuperBLT falls back to default_value")

	-- -----------------------------------------------------------------------
	-- The user-visible regression, end to end
	-- -----------------------------------------------------------------------
	-- Change settings, persist, then reload the way a lobby -> heist transition
	-- does, and check the rebuilt menu shows what was saved.

	Config:set("profile", "hardcore")
	Config:set("log_level", "debug")
	Config:set("enable_e5_camera_handoff", false)
	Config:set("enable_x1_missed_checkin", true)

	T.ok(Config:save(), "the changed settings persist")

	-- The re-exec: drop everything held in memory and read it back off disk.
	Config._data = nil

	T.ok(Config:load(), "the reloaded mod finds its settings file")
	T.eq(Config:get("profile"), "hardcore", "the profile survived the reload")

	local reloaded = Config:menu_view()
	local by_id = {}

	for _, item in ipairs(valued_items()) do
		by_id[item.id] = item
	end

	T.eq(blt_resolve(by_id.profile, reloaded), 3, "the rebuilt profile choice shows hardcore")
	T.eq(blt_resolve(by_id.log_level, reloaded), 4, "the rebuilt log choice shows debug")
	T.eq(blt_resolve(by_id.enable_e5_camera_handoff, reloaded), false,
		"the rebuilt camera toggle shows what was saved")
	T.eq(blt_resolve(by_id.enable_x1_missed_checkin, reloaded), true,
		"the rebuilt checkin toggle shows what was saved")

	-- -----------------------------------------------------------------------
	-- Liveness
	-- -----------------------------------------------------------------------
	-- SuperBLT reads the data table inside a deferred hook closure, so a snapshot
	-- taken when the menu was registered can be read back after the settings moved.

	local held = Config:menu_view()

	Config:set("profile", "vanilla_plus")

	T.eq(held.profile, 1, "the view held across a change reads the new value, not a snapshot")

	Config:set("log_level", "off")

	T.eq(held.log_level, 1, "an enum still reads back as its index")

	-- Leave the config as the rest of the run expects.
	Config:set("profile", "vanilla_plus")
	Config:set("log_level", "warn")
	Config:set("enable_e5_camera_handoff", true)
	Config:set("enable_x1_missed_checkin", false)
	Config:save()
end
