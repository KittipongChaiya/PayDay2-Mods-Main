-- Dynamic Negotiation System :: options menu + localization
--
-- Hooked onto lib/managers/menumanager. Registers the BLT options page and the
-- localized strings it uses. The whole menu is best-effort: if anything here fails
-- the mod still runs perfectly on its saved or default settings -- the menu is only
-- a convenience for changing them.
--
-- Callbacks are generated from config.SPEC rather than written out one per setting,
-- so adding a balancing knob means adding one SPEC entry, one options.json item and
-- two localization strings -- and never touching this file.

-- Guarded for the same reason as boot.lua: a raise here would escape into the BLT
-- hook runner during menumanager load rather than costing only the options page.
local ok_boot, boot_err = pcall(dofile, ModPath .. "lua/init.lua")
if not ok_boot then
	local engine_log = rawget(_G, "log")
	if type(engine_log) == "function" then
		engine_log("[DNS] FATAL: bootstrap failed: " .. tostring(boot_err))
	end
	return
end

local DNS = _G.DynamicNegotiation
local menu_file = ModPath .. "menu/options.json"
local loc_file = ModPath .. "loc/english.txt"

-- The menu callback name for a setting. options.json references these by name, and
-- a test checks that every name it references is actually registered.
function DNS.menu_callback_name(key)
	return "dns_set_" .. key
end

-- Install one callback per setting onto the BLT callback handler. Each writes
-- through config.set, which validates and clamps, so a menu item declaring a wrong
-- range cannot put an out-of-range value into the settings.
function DNS.register_menu_callbacks(handler)
	if type(handler) ~= "table" then return 0 end

	local registered = 0
	for key, spec in pairs(DNS.config.SPEC) do
		handler[DNS.menu_callback_name(key)] = function(_, item)
			local raw = item and item.value and item:value()
			if spec.type == "boolean" then
				DNS.config.set(key, raw == "on" or raw == true)
			else
				DNS.config.set(key, tonumber(raw))
			end
			DNS.config.save()
		end
		registered = registered + 1
	end
	return registered
end

if rawget(_G, "Hooks") then
	Hooks:Add("LocalizationManagerPostInit", "DNS_Localization", function(loc)
		pcall(function() loc:load_localization_file(loc_file) end)
	end)

	Hooks:Add("MenuManagerInitialize", "DNS_MenuInit", function()
		DNS.register_menu_callbacks(rawget(_G, "MenuCallbackHandler"))
		pcall(function()
			MenuHelper:LoadFromJsonFile(menu_file, DNS, DNS.config.snapshot())
		end)
	end)
end
