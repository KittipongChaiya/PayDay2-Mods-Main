-- All Perk Decks Active - options menu
--
-- Adds an options page under BLT's "Mod Options" menu with three toggles and a
-- "re-apply now" button, using the explicit MenuHelper builder API (the most
-- widely supported way to add a BLT mod menu). This file loads localization and
-- builds the menu; all option state lives in APDA.settings.
--
-- The menu is optional: if MenuHelper is unavailable the mod still runs, it just
-- has no in-game options page (settings can be edited in the JSON settings file).

local APDA = _G.AllPerkDecksActive
if not APDA then
	log("[All Perk Decks Active] core module missing; menu not registered.")
	return
end

if APDA._menu_registered then
	return
end
APDA._menu_registered = true

-- ModPath is provided by SuperBLT inside hook scripts. Captured for the loc load,
-- which happens later (outside this scope).
APDA.MOD_PATH = APDA.MOD_PATH or ModPath

local MENU_ID = "all_perk_decks_active_options"

-- Reads a toggle item's value across BLT versions ("on"/"off" strings or bool).
local function toggle_is_on(item)
	local value = item:value()
	return value == "on" or value == true or value == 1
end

-- Load this mod's localization strings before any menu displays them.
Hooks:Add("LocalizationManagerPostInit", "AllPerkDecksActive_Localization", function(loc)
	local path = (APDA.MOD_PATH or "") .. "loc/english.txt"
	local ok, err = pcall(function()
		loc:load_localization_file(path)
	end)
	if not ok then
		APDA:log("Could not load localization: " .. tostring(err))
	end
end)

-- Define the menu callbacks once, as early as menu setup. Kept out of the build
-- hooks so they exist regardless of build order.
Hooks:Add("MenuManagerInitialize", "AllPerkDecksActive_Callbacks", function(menu_manager)
	MenuCallbackHandler.apda_toggle_enabled = function(self, item)
		APDA.settings.enabled = toggle_is_on(item)
		APDA:save_settings()
		APDA:apply_all()
	end

	MenuCallbackHandler.apda_toggle_apply_in_multiplayer = function(self, item)
		APDA.settings.apply_in_multiplayer = toggle_is_on(item)
		APDA:save_settings()
		APDA:apply_all()
	end

	MenuCallbackHandler.apda_toggle_verbose_logging = function(self, item)
		APDA.settings.verbose_logging = toggle_is_on(item)
		APDA:save_settings()
	end

	MenuCallbackHandler.apda_reapply = function(self, item)
		APDA:apply_all()
	end

	MenuCallbackHandler.apda_on_back = function(self, item)
		APDA:save_settings()
	end
end)

-- Create the (empty) custom menu.
Hooks:Add("MenuManagerSetupCustomMenus", "AllPerkDecksActive_SetupMenu", function(menu_manager, nodes)
	if MenuHelper and MenuHelper.NewMenu then
		MenuHelper:NewMenu(MENU_ID)
	end
end)

-- Populate it with the toggles and button.
Hooks:Add("MenuManagerPopulateCustomMenu", "AllPerkDecksActive_PopulateMenu", function(menu_manager, nodes)
	if not (MenuHelper and MenuHelper.AddToggle) then
		APDA:log("MenuHelper unavailable; options page not created (mod still runs).")
		return
	end

	MenuHelper:AddToggle({
		id = "apda_enabled",
		title = "apda_enabled_title",
		desc = "apda_enabled_desc",
		callback = "apda_toggle_enabled",
		value = APDA.settings.enabled,
		menu_id = MENU_ID,
		priority = 100,
	})

	MenuHelper:AddToggle({
		id = "apda_apply_in_multiplayer",
		title = "apda_apply_in_multiplayer_title",
		desc = "apda_apply_in_multiplayer_desc",
		callback = "apda_toggle_apply_in_multiplayer",
		value = APDA.settings.apply_in_multiplayer,
		menu_id = MENU_ID,
		priority = 90,
	})

	MenuHelper:AddToggle({
		id = "apda_verbose_logging",
		title = "apda_verbose_logging_title",
		desc = "apda_verbose_logging_desc",
		callback = "apda_toggle_verbose_logging",
		value = APDA.settings.verbose_logging,
		menu_id = MENU_ID,
		priority = 80,
	})

	MenuHelper:AddButton({
		id = "apda_reapply",
		title = "apda_reapply_title",
		desc = "apda_reapply_desc",
		callback = "apda_reapply",
		menu_id = MENU_ID,
		priority = 70,
	})
end)

-- Build the menu node and attach it under BLT's "Mod Options" (blt_options) menu.
Hooks:Add("MenuManagerBuildCustomMenus", "AllPerkDecksActive_BuildMenu", function(menu_manager, nodes)
	if not (MenuHelper and MenuHelper.BuildMenu) then
		return
	end

	nodes[MENU_ID] = MenuHelper:BuildMenu(MENU_ID, { back_callback = "apda_on_back" })

	local parent = nodes.blt_options or nodes.mod_options or nodes.main
	if parent then
		MenuHelper:AddMenuItem(parent, MENU_ID, "apda_menu_title", "apda_menu_desc")
	else
		APDA:log("Could not find a parent menu to attach the options page.")
	end
end)
