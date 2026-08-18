-- Objective Intelligence Highlight :: menu / schema agreement
--
-- Three things have to agree for a setting to be changeable in-game: the schema
-- in config.lua, an item in menu/options.json, and a callback on
-- MenuCallbackHandler. menu.lua generates the callbacks from the schema by the
-- convention `oih_set_<key>`; these checks hold the other two sides to it.

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	return OIH
end

local function menu_items()
	local text = mock.read_file("menu/options.json")
	T.truthy(text, "menu/options.json is readable")
	local items = {}
	for _, block in ipairs(mock.json_items(text)) do
		items[#items + 1] = { fields = mock.json_strings(block), raw = block }
	end
	return items, text
end

-- Menu items keyed by the setting they drive.
local function items_by_setting()
	local by_setting = {}
	for _, item in ipairs(menu_items()) do
		local value = item.fields.value
		if value then by_setting[value] = item end
	end
	return by_setting
end

T.test("the menu page targets the SuperBLT options menu", function()
	fresh()
	local _, text = menu_items()
	local top = mock.json_strings(text)
	T.eq(top.parent_menu_id, "blt_options", "appears under Mod Options")
	T.truthy(top.menu_id, "has its own menu id")
end)

T.test("every menu-facing setting has an item", function()
	local OIH = fresh()
	local by_setting = items_by_setting()
	for key, spec in pairs(OIH.config.SCHEMA) do
		if spec.menu ~= false then
			T.truthy(by_setting[key], "no menu item for setting '" .. key .. "'")
		end
	end
end)

T.test("every item follows the callback naming convention menu.lua generates", function()
	fresh()
	local by_setting = items_by_setting()
	for key, item in pairs(by_setting) do
		T.eq(item.fields.callback, "oih_set_" .. key, "callback name for '" .. key .. "'")
	end
end)

T.test("no menu item refers to a setting that does not exist", function()
	local OIH = fresh()
	for setting in pairs(items_by_setting()) do
		T.truthy(OIH.config.SCHEMA[setting], "unknown setting referenced by the menu: " .. setting)
	end
end)

T.test("file-only settings deliberately have no menu item", function()
	local OIH = fresh()
	local by_setting = items_by_setting()
	local file_only = 0
	for key, spec in pairs(OIH.config.SCHEMA) do
		if spec.menu == false then
			file_only = file_only + 1
			T.eq(by_setting[key], nil, "'" .. key .. "' is file-only and should not appear in the menu")
		end
	end
	T.truthy(file_only > 0, "the exemption is actually used, so the rule is exercised")
end)

T.test("every colour category has a palette slider covering the whole palette", function()
	local OIH = fresh()
	local by_setting = items_by_setting()
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local key = OIH.config.CATEGORY_PALETTE_KEY[category]
		local item = by_setting[key]
		T.truthy(item, category .. " has a palette slider")
		T.eq(item.fields.type, "slider", category .. " uses a slider")
		T.truthy(item.raw:find('"min": 1', 1, true), category .. " slider starts at the first colour")
		T.truthy(item.raw:find('"max": ' .. #OIH.const.COLOR_PRESETS, 1, true),
			category .. " slider reaches the last colour")
	end
end)

T.test("slider bounds match the schema", function()
	local OIH = fresh()
	for setting, item in pairs(items_by_setting()) do
		local spec = OIH.config.SCHEMA[setting]
		if item.fields.type == "slider" then
			T.eq(spec.type, "number", setting .. " is a number in the schema")
			T.truthy(item.raw:find('"min": ' .. spec.min, 1, true), setting .. " min matches the schema")
			T.truthy(item.raw:find('"max": ' .. spec.max, 1, true), setting .. " max matches the schema")
		elseif item.fields.type == "toggle" then
			T.eq(spec.type, "bool", setting .. " is a boolean in the schema")
		end
	end
end)

T.test("every item has an id, a title and a description", function()
	fresh()
	for _, item in ipairs(menu_items()) do
		T.truthy(item.fields.id, "item has an id")
		if item.fields.type ~= "divider" then
			T.truthy(item.fields.title, item.fields.id .. " has a title")
			T.truthy(item.fields.description, item.fields.id .. " has a description")
		end
	end
end)

T.test("item ids are unique", function()
	fresh()
	local seen = {}
	for _, item in ipairs(menu_items()) do
		local id = item.fields.id
		T.falsy(seen[id], "duplicate menu item id: " .. tostring(id))
		seen[id] = true
	end
end)

T.test("the diagnostic and reset buttons are wired to real callbacks", function()
	fresh()
	local callbacks = {}
	for _, item in ipairs(menu_items()) do
		if item.fields.type == "button" then callbacks[item.fields.callback] = true end
	end
	T.truthy(callbacks.oih_report, "diagnostic report button present")
	T.truthy(callbacks.oih_reset_defaults, "reset button present")
end)

T.test("setting a palette slider writes through to the drawn colour", function()
	local OIH = fresh()
	local CAT = OIH.const.CATEGORY
	-- This is what the generated menu callback does for a palette item.
	OIH.config:set_palette(CAT.PRIMARY, 5)
	T.eq(OIH.config:get("palette_primary"), 5, "index stored for the slider")

	local want = OIH.const.palette_rgb(5)
	local r, g, b = OIH.config:get_color("color_primary")
	T.near(r, want[1], 1e-6, "red written through")
	T.near(g, want[2], 1e-6, "green written through")
	T.near(b, want[3], 1e-6, "blue written through")
end)

T.test("an out-of-range palette index is clamped rather than rejected", function()
	local OIH = fresh()
	OIH.config:set_palette(OIH.const.CATEGORY.ESCAPE, 999)
	T.eq(OIH.config:get("palette_escape"), #OIH.const.COLOR_PRESETS, "clamped to the last colour")
	local want = OIH.const.palette_rgb(#OIH.const.COLOR_PRESETS)
	T.near(select(1, OIH.config:get_color("color_escape")), want[1], 1e-6, "colour follows")
end)

T.test("set_palette declines an unknown category", function()
	local OIH = fresh()
	T.falsy(OIH.config:set_palette("no_such_category", 1), "declined")
end)

T.test("the default palette indices match the default colours", function()
	local OIH = fresh()
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local index = OIH.config:get(OIH.config.CATEGORY_PALETTE_KEY[category])
		T.eq(index, OIH.const.DEFAULT_PALETTE[category], category .. " default index")
		local want = OIH.const.palette_rgb(index)
		local r, g, b = OIH.config:get_color(OIH.config.CATEGORY_COLOR_KEY[category])
		T.near(r, want[1], 1e-6, category .. " default red agrees")
		T.near(g, want[2], 1e-6, category .. " default green agrees")
		T.near(b, want[3], 1e-6, category .. " default blue agrees")
	end
end)
