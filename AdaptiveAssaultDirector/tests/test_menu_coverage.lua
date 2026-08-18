local mock = _G.__AAD_mock
local T = _G.__AAD_T

T.test("menu: every options.json id and title has a localization string", function()
	local json_src = io.open(mock._root .. "/menu/options.json", "r"):read("*a")
	local loc_src = io.open(mock._root .. "/loc/english.txt", "r"):read("*a")
	for key in json_src:gmatch('"(aad_[%w_]+)"') do
		T.truthy(loc_src:find('"' .. key .. '"', 1, true), "missing loc: " .. key)
	end
end)

T.test("menu: options.json wires the three settings with aad_ callbacks", function()
	local src = io.open(mock._root .. "/menu/options.json", "r"):read("*a")
	T.truthy(src:find('"id": "enabled"', 1, true))
	T.truthy(src:find('"id": "strength"', 1, true))
	T.truthy(src:find('"id": "band"', 1, true))
	T.truthy(src:find('"aad_toggle_enabled"', 1, true))
	T.truthy(src:find('"aad_set_strength"', 1, true))
	T.truthy(src:find('"aad_set_band"', 1, true))
	-- MenuHelper contract: "value" is the KEY into the settings data table
	-- (MENU._settings), and "default_value" carries the literal fallback.
	T.truthy(src:find('"value": "enabled"', 1, true))
	T.truthy(src:find('"value": "strength"', 1, true))
	T.truthy(src:find('"value": "band"', 1, true))
	T.truthy(src:find('"default_value"', 1, true))
end)

T.test("menu: band presets are complete and ordered narrow/default/wide", function()
	mock.fresh_aad()
	mock.load_all({ "core/util.lua", "core/log.lua", "config.lua" })
	-- menu.lua guards its BLT-only sections; loading headless must not error
	mock.load("menu.lua")
	local MENU = _G.AdaptiveAssaultDirector.menu
	T.truthy(MENU)
	local p = MENU.BAND_PRESETS
	T.eq(#p, 3)
	T.near(p[1].lo, 0.45); T.near(p[1].hi, 0.55)
	T.near(p[2].lo, 0.40); T.near(p[2].hi, 0.60)
	T.near(p[3].lo, 0.30); T.near(p[3].hi, 0.70)
	MENU.apply_band(2)
	T.near(_G.AdaptiveAssaultDirector.config.get("band_lo"), 0.40)
	MENU.apply_band(3)
	T.near(_G.AdaptiveAssaultDirector.config.get("band_hi"), 0.70)
end)

T.test("menu: the diagnostic and log-level controls are wired", function()
	local src = io.open(mock._root .. "/menu/options.json", "r"):read("*a")
	T.truthy(src:find('"id": "log_level"', 1, true), "no log_level item")
	T.truthy(src:find('"aad_set_log_level"', 1, true), "no log_level callback")
	T.truthy(src:find('"value": "log_level"', 1, true), "log_level not bound to the settings key")
	T.truthy(src:find('"aad_run_diagnostic"', 1, true), "no diagnostic button callback")
end)

T.test("menu: log levels are ordered debug/info/warn/off and apply through", function()
	mock.fresh_aad()
	mock.load_all({ "core/util.lua", "core/log.lua", "config.lua" })
	mock.load("menu.lua")
	local AAD = _G.AdaptiveAssaultDirector
	local MENU = AAD.menu
	T.eq(#MENU.LOG_LEVELS, 4)
	T.eq(MENU.LOG_LEVELS[1], "debug")
	T.eq(MENU.LOG_LEVELS[2], "info")
	T.eq(MENU.LOG_LEVELS[3], "warn")
	T.eq(MENU.LOG_LEVELS[4], "off")
	-- The default settings index must name the config default, or the menu
	-- silently changes the log level the first time it is opened.
	T.eq(MENU.LOG_LEVELS[MENU._settings.log_level], AAD.config.defaults.log_level)
	MENU.apply_log_level(1)
	T.eq(AAD.config.get("log_level"), "debug")
	MENU.apply_log_level(4)
	T.eq(AAD.config.get("log_level"), "off")
	-- An out-of-range index must fall back rather than blank the level.
	MENU.apply_log_level(99)
	T.eq(AAD.config.get("log_level"), AAD.config.defaults.log_level)
end)

T.test("menu: apply_settings carries the log level as well as band and strength", function()
	mock.fresh_aad()
	mock.load_all({ "core/util.lua", "core/log.lua", "config.lua" })
	mock.load("menu.lua")
	local AAD = _G.AdaptiveAssaultDirector
	AAD.menu.apply_settings({ enabled = true, strength = 0.5, band = 1, log_level = 3 })
	T.eq(AAD.config.get("log_level"), "warn")
	T.near(AAD.config.get("band_lo"), 0.45)
	T.near(AAD.config.get("strength"), 0.5)
end)
