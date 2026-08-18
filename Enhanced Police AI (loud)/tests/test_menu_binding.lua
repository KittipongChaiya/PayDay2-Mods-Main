-- Enhanced Police AI :: menu <-> settings binding
--
-- test_menu_coverage proves every setting APPEARS in the menu. This file proves
-- every setting is BOUND to it, which is a different claim and the one that was
-- false: the menu shipped with SuperBLT's two value fields confused, so every item
-- was built with a nil value and the stored settings were never displayed.
--
-- SuperBLT's contract (MenuHelper.lua, inside the MenuManagerPopulateCustomMenus
-- closure) is exactly this:
--
--     local value = item.default_value
--     if data_table and data_table[item.value] ~= nil then
--         value = data_table[item.value]
--     end
--
-- so "value" is the KEY to read from the data table and "default_value" is the
-- literal fallback -- not the other way round. That loop is reproduced verbatim
-- below, because a paraphrase of it is what the previous suite was asserting.
--
-- Why this matters beyond cosmetics: the menu is also the WRITE path. An item built
-- with the wrong value writes that wrong value back through config.set on the first
-- touch, so a display bug here corrupts the saved file.

local T = _G.__EPA_T
local mock = _G.__EPA_mock
local root = _G.__EPA_ROOT

local J = dofile(root .. "/tests/support/json.lua")

local function read(path)
	local fh = io.open(path, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	return body
end

mock.fresh_epa()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
local EPA = _G.EnhancedPoliceAI
local C = EPA.config
local U = EPA.util
C.reset()

local raw = read(root .. "/menu/options.json")
local menu = raw and J.decode(raw)

-- Every item that carries a setting. Dividers are layout, not bindings.
local function bound_items()
	local out = {}
	for _, item in ipairs((menu and menu.items) or {}) do
		if item.type ~= "divider" then out[#out + 1] = item end
	end
	return out
end

-- What the spec says this setting's menu-side default should be. A multiple_choice
-- exchanges 1-based indices, so an enum's default is its position, not its name.
local function expected_default(key)
	local entry = C.spec[key]
	if not entry then return nil end
	if entry.kind == "enum" then return U.index_of(entry.values, entry.default) end
	return entry.default
end

-- SuperBLT's own resolution step, transcribed.
local function blt_resolve(item, data_table)
	local value = item.default_value
	if data_table and data_table[item.value] ~= nil then
		value = data_table[item.value]
	end
	return value
end

T.test("the JSON support parses the menu definition at all", function()
	T.truthy(raw, "menu/options.json is readable")
	T.truthy(menu, "menu/options.json parses")
	T.eq(type(menu.items), "table", "it declares an items array")
	T.truthy(#menu.items > 0, "the items array is not empty")

	-- Guard the parser itself: a decoder that quietly returns nil would make every
	-- assertion below vacuous.
	local probe = J.decode('{"a":1,"b":[true,false],"c":"x","d":0.25,"e":{"f":-3}}')
	T.eq(probe.a, 1)
	T.eq(probe.b[1], true)
	T.eq(probe.b[2], false)
	T.eq(probe.c, "x")
	T.eq(probe.d, 0.25)
	T.eq(probe.e.f, -3)
end)

T.test("every bound menu item names its setting in the 'value' field", function()
	for _, item in ipairs(bound_items()) do
		T.eq(type(item.value), "string",
			"item '" .. tostring(item.id) .. "': 'value' must be the data-table KEY " ..
			"(a string), not the literal default")
		T.truthy(C.spec[item.value],
			"item '" .. tostring(item.id) .. "': 'value' names '" .. tostring(item.value) ..
			"', which is not a setting in the spec")
		T.eq(item.value, item.id,
			"item '" .. tostring(item.id) .. "': 'value' should name the item's own setting")
	end
end)

T.test("every bound menu item declares a default_value", function()
	for _, item in ipairs(bound_items()) do
		T.truthy(item.default_value ~= nil,
			"item '" .. tostring(item.id) .. "': no 'default_value', so SuperBLT has " ..
			"nothing to fall back to and builds the item with nil")
	end
end)

T.test("each default_value matches the spec's default for that setting", function()
	for _, item in ipairs(bound_items()) do
		local want = expected_default(item.id)
		T.eq(item.default_value, want,
			"item '" .. tostring(item.id) .. "': default_value disagrees with the spec")
	end
end)

T.test("SuperBLT resolves every item to the value the config currently holds", function()
	C.reset()
	local view = C.menu_view()
	for _, item in ipairs(bound_items()) do
		local resolved = blt_resolve(item, view)
		T.truthy(resolved ~= nil,
			"item '" .. tostring(item.id) .. "' resolves to nil -- this is the bug: the " ..
			"menu is built with no value at all")
		T.eq(resolved, expected_default(item.id),
			"item '" .. tostring(item.id) .. "' does not resolve to its current setting")
	end
end)

-- The user-visible regression, end to end: change settings, persist, then rebuild
-- the state the way a lobby -> heist transition does (PAYDAY 2 re-execs the whole
-- Lua state on every setup change -- coresetup.lua:490 -- so the mod is torn down
-- and reloaded, and the menu is repopulated from scratch).
T.test("settings survive a state re-exec and are shown by the rebuilt menu", function()
	C.reset()
	C.set("aggression", 0.25)
	C.set("suppression", false)
	C.set("budget_groups", 40)
	C.set("log_level", "warn")
	T.truthy(C.save(), "the changed settings persist")

	-- The re-exec: a brand new namespace, modules loaded again, settings read back
	-- off disk. Nothing survives in memory.
	mock.fresh_epa()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	local C2 = _G.EnhancedPoliceAI.config
	T.truthy(C2.load(), "the reloaded mod finds its settings file")

	local view = C2.menu_view()
	local by_id = {}
	for _, item in ipairs(bound_items()) do by_id[item.id] = item end

	T.eq(blt_resolve(by_id.aggression, view), 0.25, "the aggression slider shows what was saved")
	T.eq(blt_resolve(by_id.suppression, view), false, "the suppression toggle shows what was saved")
	T.eq(blt_resolve(by_id.budget_groups, view), 40, "the budget slider shows what was saved")
	T.eq(blt_resolve(by_id.log_level, view), U.index_of(C2.LOG_LEVELS, "warn"),
		"the log level choice shows what was saved, as an index")
	T.eq(blt_resolve(by_id.preset, view), U.index_of(C2.PRESET_NAMES, "custom"),
		"a hand-tuned dial moved the preset to custom, and the menu shows that")

	-- Restore the shared namespace for anything loaded after this file.
	mock.fresh_epa()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
end)

-- SuperBLT reads item.value for EVERY item before it branches on type, so a divider
-- -- which has neither -- indexes the data table with nil. The view is a metatable,
-- so that reaches __index; if it raised, the populate closure would die and take the
-- whole options menu with it.
T.test("the view tolerates the nil lookups dividers produce", function()
	local view = _G.EnhancedPoliceAI.config.menu_view()
	local absent = nil
	local ok, err = pcall(function() return view[absent] end)
	T.truthy(ok, "indexing the view with nil raised: " .. tostring(err))
	T.eq(select(2, pcall(function() return view[absent] end)), nil, "and yields nil")

	local ok2, unknown = pcall(function() return view.not_a_setting end)
	T.truthy(ok2, "an unknown key raised: " .. tostring(unknown))
	T.eq(unknown, nil, "an unknown key yields nil, so BLT falls back to default_value")

	-- Every divider in the real file, walked the way BLT walks it.
	for _, item in ipairs((menu and menu.items) or {}) do
		if item.type == "divider" then
			local fine = pcall(blt_resolve, item, view)
			T.truthy(fine, "resolving a divider raised")
		end
	end
end)

T.test("the menu view reflects later changes rather than a stale snapshot", function()
	local C3 = _G.EnhancedPoliceAI.config
	C3.reset()
	local view = C3.menu_view()
	T.eq(view.aggression, C3.spec.aggression.default, "the view starts at the current value")

	-- SuperBLT reads the data table inside a deferred hook closure, not at the call
	-- to LoadFromJsonFile, so a snapshot taken at registration time can be read back
	-- after the values have moved on.
	C3.set("aggression", 0.9)
	T.eq(view.aggression, 0.9, "the same view now reads the updated value")

	C3.set("log_level", "debug")
	T.eq(view.log_level, U.index_of(C3.LOG_LEVELS, "debug"),
		"an enum still reads back as its index")

	C3.reset()
end)
