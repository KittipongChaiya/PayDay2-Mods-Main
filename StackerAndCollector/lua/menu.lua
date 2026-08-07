-- Stacker And Collector :: options page + localization
--
-- Best-effort throughout: if anything here fails, the mod still runs on its
-- saved or default settings. The menu is only a convenience for changing them.

dofile(ModPath .. "lua/init.lua")

local SNC = _G.StackerAndCollector
local loc_file = ModPath .. "loc/english.txt"
local menu_file = ModPath .. "menu/options.json"

Hooks:Add("LocalizationManagerPostInit", "StackerAndCollector_Localization", function(loc)
	pcall(function()
		loc:load_localization_file(loc_file)
	end)
end)

Hooks:Add("MenuManagerInitialize", "StackerAndCollector_MenuInit", function(menu_manager)
	-- Toggle items report the strings "on"/"off"; sliders report numbers.
	local function on_toggle(key)
		return function(_, item)
			SNC.config:set(key, item:value() == "on")
		end
	end

	local function on_number(key)
		return function(_, item)
			SNC.config:set(key, tonumber(item:value()))
		end
	end

	MenuCallbackHandler.snc_set_enabled = on_toggle("enabled")
	MenuCallbackHandler.snc_set_unblock_repeat_pickups = on_toggle("unblock_repeat_pickups")
	MenuCallbackHandler.snc_set_respect_pickup_groups = on_toggle("respect_pickup_groups")
	MenuCallbackHandler.snc_set_include_cable_ties = on_toggle("include_cable_ties")
	MenuCallbackHandler.snc_set_transfer_full_stack = on_toggle("transfer_full_stack")
	MenuCallbackHandler.snc_set_stack_cap = on_number("stack_cap")
	MenuCallbackHandler.snc_set_log_level = on_number("log_level")

	pcall(function()
		MenuHelper:LoadFromJsonFile(menu_file, SNC, SNC.config.settings)
	end)
end)
