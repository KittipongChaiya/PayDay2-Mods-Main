-- Adaptive Assault Director :: Mod Options page + settings persistence.
-- Loadable headless (BLT-only sections are guarded) so the preset table and
-- band mapping are testable. Creates no globals besides the AAD namespace.

if not (_G.AdaptiveAssaultDirector and _G.AdaptiveAssaultDirector._loaded) and _G.ModPath then
	dofile(ModPath .. "lua/init.lua")
end

local AAD = _G.AdaptiveAssaultDirector
local MENU = {}
AAD.menu = MENU

-- ModPath is only valid while THIS mod's script is executing; BLT re-points
-- it before each mod loads. The deferred hook closures below run much later,
-- when ModPath belongs to whichever mod loaded last -- so capture it now.
local mod_path = _G.ModPath

MENU.BAND_PRESETS = {
	{ lo = 0.45, hi = 0.55 }, -- narrow
	{ lo = 0.40, hi = 0.60 }, -- default
	{ lo = 0.30, hi = 0.70 }, -- wide
}

function MENU.apply_band(index)
	local p = MENU.BAND_PRESETS[index] or MENU.BAND_PRESETS[2]

	AAD.config.set("band_lo", p.lo)
	AAD.config.set("band_hi", p.hi)
end

MENU._settings = { enabled = true, strength = 0.7, band = 2 }

function MENU.apply_settings(s)
	AAD.config.set("enabled", s.enabled and true or false)
	AAD.config.set("strength", type(s.strength) == "number" and s.strength or 0.7)
	MENU.apply_band(s.band or 2)
end

local function settings_path()
	return SavePath .. "adaptive_assault_director.json"
end

function MENU.save()
	local f = io.open(settings_path(), "w")

	if not f then
		AAD.log.warn("could not write settings to " .. settings_path())

		return
	end

	f:write(json.encode(MENU._settings))
	f:close()
end

function MENU.load()
	local f = io.open(settings_path(), "r")

	if not f then
		return
	end

	local ok, data = pcall(json.decode, f:read("*a"))
	f:close()

	if ok and type(data) == "table" then
		for k, v in pairs(data) do
			MENU._settings[k] = v
		end
	end
end

-- BLT-only wiring; absent in headless tests.
if _G.Hooks and _G.MenuHelper then
	Hooks:Add("LocalizationManagerPostInit", "aad_loc", function(loc)
		loc:load_localization_file(mod_path .. "loc/english.txt")
	end)

	Hooks:Add("MenuManagerInitialize", "aad_menu_init", function(menu_manager)
		MENU.load()
		MENU.apply_settings(MENU._settings)

		MenuCallbackHandler.aad_toggle_enabled = function(self, item)
			MENU._settings.enabled = item:value() == "on"
			AAD.controller.set_enabled(MENU._settings.enabled)
			MENU.save()
		end

		MenuCallbackHandler.aad_set_strength = function(self, item)
			MENU._settings.strength = item:value()
			AAD.config.set("strength", MENU._settings.strength)
			MENU.save()
		end

		MenuCallbackHandler.aad_set_band = function(self, item)
			MENU._settings.band = item:value()
			MENU.apply_band(MENU._settings.band)
			MENU.save()
		end

		MenuCallbackHandler.aad_menu_closed = function(self)
			MENU.save()
		end

		MenuHelper:LoadFromJsonFile(mod_path .. "menu/options.json", MenuCallbackHandler, MENU._settings)
	end)
end
