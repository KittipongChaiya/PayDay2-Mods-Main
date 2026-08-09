-- Enhanced Team AI (loud) :: options page
--
-- Hooked onto lib/managers/menumanager. The page itself is menu/options.json.
--
-- Callbacks MUST live on MenuCallbackHandler. That is where the menu system
-- resolves an item's `callback` name -- not on the table handed to
-- LoadFromJsonFile, which is only the settings owner. Getting this wrong does
-- not degrade gracefully: CoreMenuItem:set_callback_handler builds
-- CoreEvent.callback(handler, handler, name), and when that name is missing the
-- engine's own error path calls class_name() on the handler, which asserts
-- "core:_lookup(...) is for debugging only!" and takes the game down before the
-- main menu appears. A private callback table cost exactly that.
--
-- One uniquely named callback per setting, generated from the schema, so the
-- names in the JSON and the functions here cannot drift, and nothing depends on
-- reading an item's internal parameters back out.
--
-- The whole menu is best-effort: if any of it fails the mod still runs on its
-- saved settings, because an options page is a convenience and a heist is not.

dofile(ModPath .. "lua/init.lua")

local ETAL = _G.EnhancedTeamAILoud
if not (ETAL and ETAL._loaded) then return end

local menu_file = ETAL.mod_path .. "menu/options.json"
local loc_file = ETAL.mod_path .. "loc/english.txt"

-- The prefix every callback and item id in options.json shares.
-- MenuCallbackHandler is global and shared with every other installed mod, so
-- the names have to be unmistakably ours.
ETAL.MENU_PREFIX = "etal_"

Hooks:Add("LocalizationManagerPostInit", "EnhancedTeamAILoud_Localization", function(loc)
	pcall(function() loc:load_localization_file(loc_file) end)
end)

Hooks:Add("MenuManagerInitialize", "EnhancedTeamAILoud_Menu", function()
	local config = ETAL.config

	-- Toggle items report "on"/"off"; sliders report numbers.
	local function on_toggle(key)
		return function(_, item)
			config:set(key, item:value() == "on")
			config:save()
		end
	end
	local function on_number(key)
		return function(_, item)
			config:set(key, tonumber(item:value()))
			config:save()
		end
	end

	for _, key in ipairs(config:keys()) do
		local spec = config.SCHEMA[key]
		if spec.type == "boolean" then
			MenuCallbackHandler[ETAL.MENU_PREFIX .. "set_" .. key] = on_toggle(key)
		elseif spec.type == "number" then
			MenuCallbackHandler[ETAL.MENU_PREFIX .. "set_" .. key] = on_number(key)
		end
	end

	-- Profiles are buttons rather than a multiple-choice item: a button is an
	-- item type a working mod in this repo already uses, and multiple_choice is
	-- not. Applying a profile changes tuning values only, never a behaviour
	-- toggle -- those stay the player's.
	for _, name in ipairs(ETAL.profiles.list()) do
		MenuCallbackHandler[ETAL.MENU_PREFIX .. "profile_" .. name] = function()
			ETAL.profiles.apply(name, config)
			config:save()
		end
	end

	MenuCallbackHandler[ETAL.MENU_PREFIX .. "report"] = function()
		ETAL.diagnostics.report()
	end

	-- A fully resolved snapshot of every setting.
	--
	-- config._values holds only what the player has changed, so handing that over
	-- would leave unset items rendering from the JSON's `default` -- and BLT
	-- resolves item state as `values[key] or default`, which turns a stored
	-- `false` back into true and a stored `log_level = 0` back into 1.
	local values = {}
	for _, key in ipairs(config:keys()) do
		values[key] = config:get(key)
	end

	pcall(function()
		MenuHelper:LoadFromJsonFile(menu_file, ETAL, values)
	end)
end)
