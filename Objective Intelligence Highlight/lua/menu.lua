-- Objective Intelligence Highlight :: options menu + localisation
--
-- Hooked onto lib/managers/menumanager. The whole menu is best-effort: if
-- anything here fails the mod still runs on its saved or default settings, and
-- the options page is only a convenience for changing them in-game.
--
-- Callbacks are generated from the settings schema rather than listed by hand, so
-- a new setting cannot be added without its menu callback appearing with it. The
-- naming convention `oih_set_<key>` is what options.json refers to, and the
-- menu-coverage test checks the three sides agree.

dofile(ModPath .. "lua/init.lua")

local OIH = _G.ObjectiveIntel
if not OIH or not OIH._loaded then return end

local menu_file = ModPath .. "menu/options.json"
local loc_file = ModPath .. "loc/english.txt"

Hooks:Add("LocalizationManagerPostInit", "OIH_Localization", function(loc)
	pcall(function() loc:load_localization_file(loc_file) end)
end)

Hooks:Add("MenuManagerInitialize", "OIH_MenuInit", function()
	local Config = OIH.config

	-- A palette slider writes through to the colour the outline is drawn with;
	-- every other setting is stored directly.
	local function palette_category(key)
		for category, palette_key in pairs(Config.CATEGORY_PALETTE_KEY) do
			if palette_key == key then return category end
		end
		return nil
	end

	local function handler(key)
		local category = palette_category(key)
		return function(_, item)
			OIH.guard.call("menu." .. key, function()
				local value = item:value()
				if category then
					Config:set_palette(category, tonumber(value))
				else
					Config:set(key, value)
				end
				Config:save()
			end)
		end
	end

	for key, spec in pairs(Config.SCHEMA) do
		if spec.menu ~= false then
			MenuCallbackHandler["oih_set_" .. key] = handler(key)
		end
	end

	MenuCallbackHandler.oih_reset_defaults = function()
		OIH.guard.call("menu.reset", function()
			Config:reset()
			Config:save()
			OIH.log:info("settings reset to defaults")
		end)
	end

	MenuCallbackHandler.oih_report = function()
		OIH.guard.call("menu.report", function()
			OIH.selftest.report()
		end)
	end

	pcall(function() MenuHelper:LoadFromJsonFile(menu_file, OIH, Config._values) end)
end)
