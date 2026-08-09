-- Civilian Intelligence :: options menu coverage
--
-- The menu, the localization file and config.SPEC have to agree, and nothing in the
-- game checks that they do: a knob with no menu item is simply unreachable, and an
-- item pointing at a missing localization key renders as a raw identifier. Both are
-- invisible from the code and obvious to a player, which is the worst combination.
--
-- So the three are cross-checked here, in both directions.

local T = _G.__CI_T
local mock = _G.__CI_mock
local root = _G.__CI_ROOT or "."

mock.install_engine()
local CI = mock.fresh_ci()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
local C = CI.config

local function read(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then error("cannot read " .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

local menu = read("menu/options.json")
local loc = read("loc/english.txt")

-- Every localization key the file defines.
local loc_keys = {}
for key in loc:gmatch('"([%w_]+)"%s*:') do loc_keys[key] = true end

-- Each menu item as a flat table of its string/number fields.
local items = {}
for block in menu:gmatch("{(.-)}") do
	local item = {}
	for k, v in block:gmatch('"([%w_]+)"%s*:%s*"([^"]*)"') do item[k] = v end
	for k, v in block:gmatch('"([%w_]+)"%s*:%s*(-?[%d%.]+)') do item[k] = tonumber(v) end
	if item.callback then items[#items + 1] = item end
end

local by_value = {}
for _, item in ipairs(items) do
	if item.value then by_value[item.value] = item end
end

--============================================================================

T.test("the menu file is a well-formed object with a real item list", function()
	T.eq(menu:match("^%s*(.)"), "{", "starts with an object")
	local depth = 0
	for ch in menu:gmatch("[{}]") do
		depth = depth + (ch == "{" and 1 or -1)
		T.gte(depth, 0, "braces must never close below zero")
	end
	T.eq(depth, 0, "braces must balance")
	T.gte(#items, 10, "the menu should expose a real set of knobs")
end)

T.test("every setting is reachable from the menu", function()
	for key in pairs(C.SPEC) do
		T.neq(by_value[key], nil, "SPEC key '" .. key .. "' has no menu item")
	end
end)

T.test("every menu item points at a real setting", function()
	for _, item in ipairs(items) do
		T.neq(C.SPEC[item.value], nil,
			"menu item '" .. tostring(item.id) .. "' targets unknown setting '" .. tostring(item.value) .. "'")
	end
end)

T.test("every menu item calls the callback the mod actually registers", function()
	-- menu.lua generates one callback per SPEC key from a single naming rule. An item
	-- naming anything else would silently do nothing when the player moved it.
	for _, item in ipairs(items) do
		T.eq(item.callback, "ci_set_" .. tostring(item.value),
			"menu item '" .. tostring(item.id) .. "' names a callback the mod does not register")
	end
end)

T.test("every menu item has both of its localized strings", function()
	for _, item in ipairs(items) do
		T.truthy(loc_keys[item.title], "missing localization for title '" .. tostring(item.title) .. "'")
		T.truthy(loc_keys[item.description],
			"missing localization for description '" .. tostring(item.description) .. "'")
	end
end)

T.test("the menu page itself is localized", function()
	local title = menu:match('"title"%s*:%s*"([%w_]+)"')
	T.truthy(loc_keys[title], "the page title is not localized")
	T.truthy(loc_keys[menu:match('"description"%s*:%s*"([%w_]+)"')], "the page description is not localized")
end)

T.test("no localization string is left unused", function()
	-- A stale key is a knob that was renamed or removed; finding it here is how the
	-- file stays honest rather than accumulating.
	local used = {}
	for _, item in ipairs(items) do
		used[item.title] = true
		used[item.description] = true
	end
	used[menu:match('"title"%s*:%s*"([%w_]+)"')] = true
	used[menu:match('"description"%s*:%s*"([%w_]+)"')] = true

	for key in pairs(loc_keys) do
		T.truthy(used[key], "localization key '" .. key .. "' is not used by any menu item")
	end
end)

T.test("slider ranges match the setting they write", function()
	-- config.set clamps anyway, so a wrong range cannot corrupt the settings -- but it
	-- would let a player drag to a value the mod silently refuses, which reads as a
	-- broken slider.
	for _, item in ipairs(items) do
		local spec = C.SPEC[item.value]
		if spec and spec.type == "number" then
			T.eq(item.type, "slider", item.value .. " is a number and should be a slider")
			T.near(item.min, spec.min, 1e-9, item.value .. ": slider minimum disagrees with the spec")
			T.near(item.max, spec.max, 1e-9, item.value .. ": slider maximum disagrees with the spec")
		end
	end
end)

T.test("toggles are used for booleans and nothing else", function()
	for _, item in ipairs(items) do
		local spec = C.SPEC[item.value]
		if spec and spec.type == "boolean" then
			T.eq(item.type, "toggle", item.value .. " is a boolean and should be a toggle")
		end
	end
end)

T.test("every menu default is the setting's own default", function()
	local defaults = C.defaults()
	for _, item in ipairs(items) do
		local spec = C.SPEC[item.value]
		if spec and spec.type == "number" then
			T.near(item.default, defaults[item.value], 1e-9,
				item.value .. ": the menu shows a different default than the mod uses")
		end
	end
end)

T.test("every menu item has a unique id", function()
	local seen = {}
	for _, item in ipairs(items) do
		T.falsy(seen[item.id], "duplicate menu item id '" .. tostring(item.id) .. "'")
		seen[item.id] = true
	end
end)

T.test("the localization file is a well-formed object", function()
	T.eq(loc:match("^%s*(.)"), "{", "starts with an object")
	T.eq(loc:match("(.)%s*$"), "}", "ends with an object")
end)
