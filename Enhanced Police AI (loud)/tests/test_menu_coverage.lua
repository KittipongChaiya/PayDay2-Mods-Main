-- Enhanced Police AI :: menu and localization coverage
--
-- A setting that exists in the spec but not in the menu is invisible to the user;
-- a menu entry whose localization id is missing renders as a raw key in-game. Both
-- happen by omission when a setting is added, so both are asserted from the spec
-- rather than eyeballed.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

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
local C = _G.EnhancedPoliceAI.config
C.reset()

local options = read(root .. "/menu/options.json")
local loc = read(root .. "/loc/english.txt")

T.test("the menu definition and the localization file both ship", function()
	T.truthy(options, "menu/options.json exists")
	T.truthy(loc, "loc/english.txt exists")
end)

T.test("every setting in the spec has a menu entry", function()
	for key in pairs(C.spec) do
		T.truthy(options:find('"' .. key .. '"', 1, true),
			"setting '" .. key .. "' is missing from menu/options.json")
	end
end)

T.test("every menu entry corresponds to a real setting", function()
	for id in options:gmatch('"id"%s*:%s*"([%w_]+)"') do
		-- The menu id and the menu itself are structural, not settings.
		if id ~= "epa_options" then
			T.truthy(C.spec[id], "menu entry '" .. id .. "' is not a setting in the spec")
		end
	end
end)

T.test("every localization id referenced by the menu is defined", function()
	for loc_id in options:gmatch('"[%w_]*title"%s*:%s*"([%w_]+)"') do
		T.truthy(loc:find('"' .. loc_id .. '"', 1, true),
			"localization id '" .. loc_id .. "' is referenced by the menu but not defined")
	end
	for loc_id in options:gmatch('"description"%s*:%s*"([%w_]+)"') do
		T.truthy(loc:find('"' .. loc_id .. '"', 1, true),
			"localization id '" .. loc_id .. "' is referenced by the menu but not defined")
	end
end)

T.test("every desc_id declared in the spec is localized", function()
	for key, entry in pairs(C.spec) do
		T.truthy(loc:find('"' .. entry.desc_id .. '"', 1, true),
			"desc_id for '" .. key .. "' is not in loc/english.txt")
		T.truthy(loc:find('"' .. entry.desc_id .. '_desc"', 1, true),
			"help text for '" .. key .. "' is not in loc/english.txt")
	end
end)

T.test("the localization file names every preset", function()
	for _, name in ipairs(C.PRESET_NAMES) do
		T.truthy(loc:find('"epa_preset_' .. name .. '"', 1, true),
			"preset '" .. name .. "' has no localized label")
	end
end)

T.test("the menu warns that the mod raises difficulty", function()
	T.truthy(loc:find("epa_menu_desc", 1, true), "the menu carries a description")
	local desc = loc:match('"epa_menu_desc"%s*:%s*"(.-)"')
	T.truthy(desc and #desc > 40, "the description is a real sentence, not a placeholder")
	T.truthy(desc:lower():find("harder") or desc:lower():find("difficult"),
		"the description tells the user the mod makes the game harder")
end)
