-- Civilian Intelligence :: options menu + localization
--
-- Hooked onto lib/managers/menumanager. Registers the BLT options page and the
-- localized strings it uses. The whole menu is best-effort: if anything here fails
-- the mod still runs perfectly on its saved or default settings -- the menu is only
-- a convenience for changing them.
--
-- Callbacks are generated from config.SPEC rather than written out one per setting,
-- so adding a knob means adding one SPEC entry, one options.json item and two
-- localization strings -- and never touching this file.

dofile(ModPath .. "lua/init.lua")

local CI = _G.CivilianIntelligence
local menu_file = ModPath .. "menu/options.json"
local loc_file = ModPath .. "loc/english.txt"

-- The menu callback name for a setting. options.json references these by name, and a
-- test checks that every name it references is actually registered.
function CI.menu_callback_name(key)
	return "ci_set_" .. key
end

-- Install one callback per setting onto the BLT callback handler. Each writes
-- through config.set, which validates and clamps, so a menu item declaring a wrong
-- range cannot put an out-of-range value into the settings.
--
-- Choosing a profile is the one callback that does more than write its own key: it
-- applies the preset's values too, which is the whole point of a preset.
function CI.register_menu_callbacks(handler)
	if type(handler) ~= "table" then return 0 end

	local registered = 0
	for key, spec in pairs(CI.config.SPEC) do
		handler[CI.menu_callback_name(key)] = function(_, item)
			local raw = item and item.value and item:value()
			if spec.type == "boolean" then
				CI.config.set(key, raw == "on" or raw == true)
			else
				CI.config.set(key, tonumber(raw))
			end
			if key == "profile" then CI.profiles.apply(CI.config.get("profile")) end
			CI.config.save()
		end
		registered = registered + 1
	end
	return registered
end

if rawget(_G, "Hooks") then
	Hooks:Add("LocalizationManagerPostInit", "CI_Localization", function(loc)
		pcall(function() loc:load_localization_file(loc_file) end)
	end)

	Hooks:Add("MenuManagerInitialize", "CI_MenuInit", function()
		CI.register_menu_callbacks(rawget(_G, "MenuCallbackHandler"))
		pcall(function()
			MenuHelper:LoadFromJsonFile(menu_file, CI, CI.config.snapshot())
		end)
	end)
end
