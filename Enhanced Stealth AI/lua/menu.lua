-- Enhanced Stealth AI -- options menu and localization (D3, mod infrastructure).
--
-- This is the only hook that is not an AI hook. It touches no gameplay code.
--
-- Two things here are load-bearing and were wrong in 1.0.0:
--
--   * menu/enhanced_stealth_ai.json gives each item a "value" naming the setting
--     to read from the table handed to LoadFromJsonFile, and a "default_value"
--     holding the literal fallback. Putting the literal in "value" made SuperBLT
--     resolve every option to nil -- see tests/test_menu_binding.lua;
--   * every setter persists. Relying on the back_callback alone loses the change
--     whenever the menu is left any other way, and PAYDAY 2 re-execs the Lua state
--     on each setup change, so anything unsaved at that moment is simply gone.

dofile(ModPath .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI or not ESAI.enabled then
	return
end

local Config = ESAI.Config
local Profiles = ESAI.Profiles
local Log = ESAI.Log

local function persist()
	Config:save()
end

-- A multiple_choice hands back a 1-based index. The name for it comes from the
-- same table the rest of the mod orders by, so the menu cannot drift from it.
local function choice_index(item)
	local raw = item and item:value()

	return tonumber(raw) and math.floor(tonumber(raw)) or nil
end

Hooks:Add("LocalizationManagerPostInit", "ESAI_Localization", function(loc)
	loc:load_localization_file(ESAI.mod_path .. "loc/english.json")
end)

Hooks:Add("MenuManagerInitialize", "ESAI_MenuManagerInitialize", function()
	function MenuCallbackHandler:ESAI_set_profile(item)
		local index = choice_index(item)
		local id = index and Profiles.ORDER[index]

		if id then
			Config:set("profile", id)
			Log:info("profile set to %s", id)
			persist()
		end
	end

	function MenuCallbackHandler:ESAI_set_log_level(item)
		local index = choice_index(item)
		-- Log.LEVELS is 0-based; the menu is 1-based.
		local level = index and Log.LEVEL_NAMES[index - 1]

		if level then
			Config:set("log_level", level)
			persist()
		end
	end

	function MenuCallbackHandler:ESAI_set_camera_handoff(item)
		local value = item:value()

		-- BLT toggles report "on"/"off"; accept a boolean too.
		Config:set("enable_e5_camera_handoff", value == true or value == "on")
		persist()
	end

	function MenuCallbackHandler:ESAI_set_missed_checkin(item)
		local value = item:value()

		Config:set("enable_x1_missed_checkin", value == true or value == "on")
		persist()
	end

	function MenuCallbackHandler:ESAI_save()
		persist()
	end

	-- Third argument is the data table each item's "value" key is resolved
	-- against. Config:menu_view() is live rather than a snapshot, because
	-- MenuHelper reads it inside a deferred hook closure.
	MenuHelper:LoadFromJsonFile(ESAI.mod_path .. "menu/enhanced_stealth_ai.json", ESAI, Config:menu_view())
end)
