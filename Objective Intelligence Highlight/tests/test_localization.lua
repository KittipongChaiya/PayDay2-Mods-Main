-- Objective Intelligence Highlight :: localisation coverage
--
-- The menu references localisation keys by name and fails silently in-game when
-- one is missing -- the player just sees the raw key. These checks are the only
-- thing standing between a renamed setting and that.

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

local function loc_text()
	local text = mock.read_file("loc/english.txt")
	T.truthy(text, "loc/english.txt is readable")
	return text
end

T.test("the localisation file parses and is not empty", function()
	fresh()
	local strings = mock.json_strings(loc_text())
	T.truthy(T.count(strings) > 0, "strings found")
end)

T.test("the menu page has a title and description", function()
	fresh()
	local strings = mock.json_strings(loc_text())
	T.truthy(strings.oih_menu_title, "page title")
	T.truthy(strings.oih_menu_desc, "page description")
end)

T.test("every localisation key is defined exactly once", function()
	fresh()
	local seen = {}
	for _, pair in ipairs(mock.json_string_pairs(loc_text())) do
		T.falsy(seen[pair.key], "duplicate key: " .. pair.key)
		seen[pair.key] = true
	end
end)

T.test("no localisation value is empty", function()
	fresh()
	for _, pair in ipairs(mock.json_string_pairs(loc_text())) do
		T.truthy(#pair.value > 0, pair.key .. " has text")
	end
end)

T.test("every key the menu references is localised", function()
	fresh()
	local strings = mock.json_strings(loc_text())
	local menu = mock.read_file("menu/options.json")
	T.truthy(menu, "menu/options.json is readable")

	for _, block in ipairs(mock.json_items(menu)) do
		local fields = mock.json_strings(block)
		for _, field in ipairs({ "title", "description" }) do
			local key = fields[field]
			if key then
				T.truthy(strings[key], "missing localisation for " .. field .. " key '" .. key .. "'")
			end
		end
	end
end)

T.test("every category is nameable in the options page", function()
	local OIH = fresh()
	local strings = mock.json_strings(loc_text())
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local key = "oih_palette_" .. category .. "_title"
		T.truthy(strings[key], category .. " has a colour label (" .. key .. ")")
	end
end)

T.test("the palette description names every colour in the palette", function()
	local OIH = fresh()
	local strings = mock.json_strings(loc_text())
	local description = strings.oih_palette_desc
	T.truthy(description, "palette description present")
	for index, preset in ipairs(OIH.const.COLOR_PRESETS) do
		T.truthy(description:lower():find(preset.id, 1, true),
			"colour " .. index .. " (" .. preset.id .. ") is named for the player")
	end
end)

T.test("the spoiler setting warns that it spoils", function()
	fresh()
	local strings = mock.json_strings(loc_text())
	local text = (strings.oih_reveal_unexposed_title .. " " .. strings.oih_reveal_unexposed_desc):lower()
	T.truthy(text:find("spoil", 1, true), "the player is told what the switch costs them")
end)
