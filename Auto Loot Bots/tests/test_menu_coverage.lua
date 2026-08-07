-- Auto Loot Bots :: every setting is reachable from the options menu
--
-- A setting a player cannot see is a setting that does not exist for them. Five
-- versions in, thirteen had accumulated with no menu entry -- including every one
-- of the v5 layers, so the entire hybrid brain was console-only.
--
-- The fix for that is not "remember to wire the menu next time"; a promise like
-- that decays on the first busy phase. This file is the mechanism instead: add a
-- key to ALB.DEFAULTS and this test fails until the key is either in
-- menu/options.json with a callback and localised strings, or listed in
-- HIDDEN below with a written reason.
--
-- Being deliberately hidden is a perfectly good answer. Having no answer is not.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local root = _G.__ALB_ROOT or "."

local function read(rel)
	local f = io.open(root .. "/" .. rel, "r")
	if not f then return nil end
	local body = f:read("*a")
	f:close()
	-- The repo ships CRLF line endings. Normalising here rather than in every
	-- pattern below keeps a stray carriage return from silently making a check
	-- match nothing -- which is a test that passes while defending nothing.
	return (body:gsub("\r", ""))
end

-- Settings intentionally kept out of the menu, each with the reason. A new entry
-- here is a decision someone has to write down, which is the point.
local HIDDEN = {
	-- Free text ("nav,jobs,scheduler"). The BLT menu has no text-entry control,
	-- and the value is only useful to someone already reading docs/LOGGING.md,
	-- which documents it alongside the console command to set it.
	log_subsystems = "free-text filter; no text input control exists, documented in docs/LOGGING.md",
}

--== the settings surface ====================================================

local function default_keys()
	local body = assert(read("lua/config.lua"), "could not read config.lua")
	local block = body:match("ALB%.DEFAULTS%s*=%s*{(.-)\n}")
	assert(block, "could not find the DEFAULTS block")
	local keys = {}
	-- `[%w_]+`, not `%w+`: Lua's %w excludes the underscore, so %w+ would capture
	-- "log" from "log_subsystems" and quietly leave most of the surface unchecked.
	for key in block:gmatch("\n\t([%w_]+)%s*=") do keys[#keys + 1] = key end
	return keys
end

local function menu_json()
	return assert(read("menu/options.json"), "could not read menu/options.json")
end

local function menu_values(body)
	local set = {}
	for value in body:gmatch('"value"%s*:%s*"([^"]+)"') do set[value] = true end
	return set
end

--== the invariant ===========================================================

T.test("every setting is in the menu or explicitly hidden with a reason", function()
	local exposed = menu_values(menu_json())
	local unreachable = {}
	for _, key in ipairs(default_keys()) do
		if not exposed[key] and not HIDDEN[key] then
			unreachable[#unreachable + 1] = key
		end
	end
	T.eq(#unreachable, 0,
		"these settings cannot be changed in-game. Add a menu entry, or list the\n" ..
		"    key in HIDDEN in this file with the reason:\n    " ..
		table.concat(unreachable, "\n    "))
end)

T.test("the hidden list does not name settings that no longer exist", function()
	-- Otherwise an exemption outlives the setting it excused and quietly weakens
	-- the check for a key someone later reuses.
	local defaults = {}
	for _, key in ipairs(default_keys()) do defaults[key] = true end
	local stale = {}
	for key in pairs(HIDDEN) do
		if not defaults[key] then stale[#stale + 1] = key end
	end
	T.eq(#stale, 0, "stale exemptions: " .. table.concat(stale, ", "))
end)

T.test("the menu does not reference settings that do not exist", function()
	-- A typo here is silent in-game: the item appears and changing it does
	-- nothing, because set_setting rejects unknown keys.
	local defaults = {}
	for _, key in ipairs(default_keys()) do defaults[key] = true end
	local unknown = {}
	for value in pairs(menu_values(menu_json())) do
		if not defaults[value] then unknown[#unknown + 1] = value end
	end
	T.eq(#unknown, 0, "menu items bound to unknown settings: " ..
		table.concat(unknown, ", "))
end)

--== each entry is actually wired ============================================

T.test("every menu item has a callback registered in menu.lua", function()
	local body = menu_json()
	local menu_lua = assert(read("lua/menu.lua"), "could not read menu.lua")
	local missing = {}
	for callback in body:gmatch('"callback"%s*:%s*"([^"]+)"') do
		if not menu_lua:find("MenuCallbackHandler%." .. callback .. "%s*=") then
			missing[#missing + 1] = callback
		end
	end
	T.eq(#missing, 0, "menu items whose callback is never defined -- the item will\n" ..
		"    appear and do nothing:\n    " .. table.concat(missing, "\n    "))
end)

T.test("every menu item has localised title and description strings", function()
	-- Without these the player sees the raw string id, which looks like a bug.
	-- english.txt is a JSON object of id -> text, so an id is defined iff it
	-- appears as a quoted key.
	local body = menu_json()
	local loc = assert(read("loc/english.txt"), "could not read english.txt")
	local defined = {}
	for id in loc:gmatch('"([^"]+)"%s*:') do defined[id] = true end
	local missing = {}
	local function want(id)
		if not defined[id] then missing[#missing + 1] = id end
	end
	for id in body:gmatch('"title"%s*:%s*"([^"]+)"') do want(id) end
	for id in body:gmatch('"description"%s*:%s*"([^"]+)"') do want(id) end
	T.eq(#missing, 0, "menu strings with no localisation:\n    " ..
		table.concat(missing, "\n    "))
end)

T.test("the localisation file parses as the game will read it", function()
	-- It is JSON, not key/value lines. Appending a plain-text line to it costs
	-- EVERY string on the page, not only the new one -- which is exactly what a
	-- careless append did while this file was being written.
	local loc = assert(read("loc/english.txt"), "could not read english.txt")
	local depth, in_string, escaped = 0, false, false
	for i = 1, #loc do
		local c = loc:sub(i, i)
		if in_string then
			if escaped then escaped = false
			elseif c == "\\" then escaped = true
			elseif c == '"' then in_string = false end
		elseif c == '"' then in_string = true
		elseif c == "{" or c == "[" then depth = depth + 1
		elseif c == "}" or c == "]" then depth = depth - 1 end
	end
	T.eq(depth, 0, "unclosed brackets in english.txt")
	T.falsy(in_string, "unterminated string in english.txt")
	T.falsy(loc:find(",%s*[}%]]"), "trailing comma in english.txt")
end)

T.test("a slider is never bound to a boolean setting, or a toggle to a number", function()
	-- A mismatched control silently writes the wrong type into the settings file.
	local body = read("lua/config.lua")
	local block = body:match("ALB%.DEFAULTS%s*=%s*{(.-)\n}")
	local kind = {}
	for key, value in block:gmatch("\n\t([%w_]+)%s*=%s*([^,\n]+)") do
		local v = value:match("^%s*(.-)%s*$")
		if v == "true" or v == "false" then kind[key] = "boolean"
		elseif tonumber(v) then kind[key] = "number" end
	end

	local json = menu_json()
	local wrong = {}
	-- Each item is a brace-delimited object; match type and value within one.
	for item in json:gmatch("{[^{}]*}") do
		local itype = item:match('"type"%s*:%s*"([^"]+)"')
		local value = item:match('"value"%s*:%s*"([^"]+)"')
		if itype and value and kind[value] then
			if itype == "toggle" and kind[value] ~= "boolean" then
				wrong[#wrong + 1] = value .. " is a number but uses a toggle"
			elseif itype == "slider" and kind[value] ~= "number" then
				wrong[#wrong + 1] = value .. " is a boolean but uses a slider"
			end
		end
	end
	T.eq(#wrong, 0, table.concat(wrong, "; "))
end)

T.test("the menu json parses as the mod will read it", function()
	-- A trailing comma or an unclosed brace costs the entire options page, and
	-- the mod otherwise runs fine -- so nobody notices until a player reports
	-- that the menu is missing.
	local body = menu_json()
	local depth, in_string, escaped = 0, false, false
	for i = 1, #body do
		local c = body:sub(i, i)
		if in_string then
			if escaped then escaped = false
			elseif c == "\\" then escaped = true
			elseif c == '"' then in_string = false end
		elseif c == '"' then in_string = true
		elseif c == "{" or c == "[" then depth = depth + 1
		elseif c == "}" or c == "]" then depth = depth - 1 end
		T.truthy(depth >= 0, "unbalanced brackets at byte " .. i)
	end
	T.eq(depth, 0, "unclosed brackets in options.json")
	T.falsy(body:find(",%s*[}%]]"), "trailing comma in options.json")
end)

--== the v5 layers specifically ==============================================

T.test("every v5 setting is reachable in-game", function()
	-- Named explicitly rather than left to the general check, because these are
	-- the ones that were console-only: a player had no way to try the hybrid
	-- brain, or to turn a layer off if it misbehaved.
	local exposed = menu_values(menu_json())
	for _, key in ipairs({
		"world_model", "influence_map", "intent_prediction", "los_sampling",
		"mission_planning", "goal_arbitration", "team_coordination",
		"interaction_fsm", "autonomous_recovery", "human_behavior",
		"human_intensity",
	}) do
		T.truthy(exposed[key], key .. " is not in the options menu")
	end
end)
