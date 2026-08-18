-- Enhanced Stealth AI -- options menu and localization (D3, mod infrastructure).
--
-- This is the only hook that is not an AI hook. It touches no gameplay code.

dofile(ModPath .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI or not ESAI.enabled then
	return
end

local Config = ESAI.Config
local Profiles = ESAI.Profiles
local Log = ESAI.Log

local LOG_ORDER = {
	"off",
	"warn",
	"info",
	"debug"
}

local function index_of(list, value)
	for i, v in ipairs(list) do
		if v == value then
			return i
		end
	end

	return 1
end

Hooks:Add("LocalizationManagerPostInit", "ESAI_Localization", function(loc)
	loc:load_localization_file(ESAI.mod_path .. "loc/english.json")
end)

Hooks:Add("MenuManagerInitialize", "ESAI_MenuManagerInitialize", function()
	-- Snapshot current settings into the index form MenuHelper expects.
	local menu_data = {
		profile = index_of(Profiles.ORDER, Config:profile_id()),
		log_level = index_of(LOG_ORDER, Config:get("log_level")),
		enable_e5_camera_handoff = Config:get("enable_e5_camera_handoff"),
		enable_x1_missed_checkin = Config:get("enable_x1_missed_checkin")
	}

	function MenuCallbackHandler:ESAI_set_profile(item)
		local id = Profiles.ORDER[math.floor(item:value())]

		if id then
			Config:set("profile", id)
			Log:info("profile set to %s", id)
		end
	end

	function MenuCallbackHandler:ESAI_set_log_level(item)
		local level = LOG_ORDER[math.floor(item:value())]

		if level then
			Config:set("log_level", level)
		end
	end

	function MenuCallbackHandler:ESAI_set_camera_handoff(item)
		Config:set("enable_e5_camera_handoff", item:value() == "on")
	end

	function MenuCallbackHandler:ESAI_set_missed_checkin(item)
		Config:set("enable_x1_missed_checkin", item:value() == "on")
	end

	function MenuCallbackHandler:ESAI_save()
		Config:save()
	end

	MenuHelper:LoadFromJsonFile(ESAI.mod_path .. "menu/enhanced_stealth_ai.json", ESAI, menu_data)
end)
