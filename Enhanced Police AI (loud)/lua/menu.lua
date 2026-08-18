-- Enhanced Police AI :: options menu entry point
--
-- Hooked onto lib/managers/menumanager. Loads the mod (whichever entry point runs
-- first wins) and registers menu/options.json with MenuHelper. The callbacks are
-- thin: they hand the value to config.set, which is the one place validation
-- happens, and persist. A menu that hands back something invalid is rejected there
-- rather than guarded here.
--
-- Every step is feature-detected. A game build or launcher without MenuHelper
-- costs the options menu and nothing else -- the mod still runs on its defaults or
-- on whatever is in the settings file.

dofile(ModPath .. "lua/init.lua")

local EPA = _G.EnhancedPoliceAI
if not EPA then return end

local C = EPA.config
local U = EPA.util

-- The multiple_choice settings are stored as strings but exchanged with the menu as
-- 1-based indices, so both directions are converted explicitly. Which settings
-- those are is read from the spec rather than restated here: a menu that keeps its
-- own copy of what the settings are is exactly how this file broke before.
local function choice_names(id)
	local entry = C.spec[id]
	if entry and entry.kind == "enum" then return entry.values end
	return nil
end

local function persist()
	C.save()
end

-- PD2 invokes a menu callback as `handler[name](handler, item)` -- coreevent.lua
-- returns `function(...) return class[func](param, ...) end` and the item is
-- passed on top of that. The first parameter is therefore the callback handler,
-- NOT the item. Getting this wrong does not raise: every option silently became a
-- no-op, which is exactly how it shipped the first time.
local function on_toggle(_handler, item)
	local value = U.call(item, "value")
	-- BLT toggles report "on"/"off" rather than a boolean.
	C.set(U.call(item, "name"), value == true or value == "on")
	persist()
end

local function on_slider(_handler, item)
	C.set(U.call(item, "name"), U.call(item, "value"))
	persist()
end

local function on_choice(_handler, item)
	local id = U.call(item, "name")
	local names = choice_names(id)
	if not names then return end

	local raw = U.call(item, "value")
	-- A multiple_choice hands back an index; accept a name too, so a hand-edited
	-- settings file cannot desynchronise the menu from the stored value.
	local name = names[U.num(raw, 0)] or (type(raw) == "string" and raw or nil)
	if not name or not U.index_of(names, name) then return end

	if id == "preset" and C.PRESETS[name] then
		C.apply_preset(name)
	else
		C.set(id, name)
	end
	persist()
end

if rawget(_G, "Hooks") then
	Hooks:Add("MenuManagerInitialize", "EPA_MenuInit", function(menu_manager)
		if not rawget(_G, "MenuHelper") then
			EPA.log:warn("MenuHelper is not available; the options menu is unavailable")
			return
		end

		MenuCallbackHandler.epa_toggle = on_toggle
		MenuCallbackHandler.epa_slider = on_slider
		MenuCallbackHandler.epa_choice = on_choice
		MenuCallbackHandler.epa_menu_closed = function() persist() end

		-- Third argument is the data table MenuHelper resolves each item's "value"
		-- key against; menu/options.json names the setting there and carries the
		-- spec default in "default_value". Getting those two the wrong way round is
		-- how every item shipped bound to nil.
		MenuHelper:LoadFromJsonFile(EPA.mod_path .. "menu/options.json", EPA, C.menu_view())
	end)

	-- Localization is registered separately so a missing file cannot stop the menu
	-- from loading -- untranslated labels are survivable, a broken menu is not.
	Hooks:Add("LocalizationManagerPostInit", "EPA_Localization", function(loc)
		U.call(loc, "load_localization_file", EPA.mod_path .. "loc/english.txt")
	end)
end
