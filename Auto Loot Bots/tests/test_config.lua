-- Auto Loot Bots :: unit tests for config (settings surface, persistence, events)

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("config.lua")

local ALB = _G.AutoLootBots

T.test("defaults are seeded into live settings", function()
	T.eq(ALB.settings.enabled, true)
	T.eq(ALB.settings.scan_interval, 0.4)
	T.truthy(ALB.DEFAULTS.w_value ~= nil) -- v2 scheduler weights present
end)

T.test("set_setting rejects unknown keys", function()
	ALB:set_setting("not_a_real_key", 123)
	T.eq(ALB.settings.not_a_real_key, nil)
end)

T.test("set_setting stores known keys", function()
	ALB:set_setting("max_looters", 3)
	T.eq(ALB.settings.max_looters, 3)
end)

T.test("settings survive a save + reload round-trip", function()
	ALB:set_setting("scan_interval", 0.7)
	ALB:set_setting("enable_relay", true)
	ALB:set_setting("w_mission", 2.5)
	-- Wipe the live table, then reload from disk.
	for k in pairs(ALB.settings) do ALB.settings[k] = nil end
	ALB:load_settings()
	T.eq(ALB.settings.scan_interval, 0.7)
	T.eq(ALB.settings.enable_relay, true)
	T.near(ALB.settings.w_mission, 2.5)
end)

T.test("set_setting emits settings_changed with key/value", function()
	local seen
	ALB.events:subscribe("settings_changed", "test", function(d) seen = d end)
	ALB:set_setting("revive_range", 1800)
	T.truthy(seen)
	T.eq(seen.key, "revive_range")
	T.eq(seen.value, 1800)
end)

T.test("reload_settings emits a reloaded settings_changed", function()
	local reloaded = false
	ALB.events:subscribe("settings_changed", "test_reload", function(d)
		if d.reloaded then reloaded = true end
	end)
	ALB:reload_settings()
	T.truthy(reloaded)
end)

T.test("is_enabled_for_mode is false without a group-AI state", function()
	_G.managers.groupai = nil
	T.falsy(ALB:is_enabled_for_mode())
end)

--== v4.1 diagnostics settings ===============================================
-- The logging layer is configured entirely through the normal settings surface,
-- so it inherits persistence, unknown-key rejection and the hot-reload event.

T.test("every diagnostics setting is part of the declared defaults surface", function()
	for _, key in ipairs({ "log_level", "log_subsystems", "log_to_file", "log_json",
		"log_color", "log_ring", "log_ring_size", "log_file_max_kb",
		"log_file_keep", "log_watchdog", "log_metrics" }) do
		T.truthy(ALB.DEFAULTS[key] ~= nil, "missing default for " .. key)
	end
end)

T.test("diagnostics default to console-only so a normal install writes no files", function()
	T.eq(ALB.DEFAULTS.log_to_file, false)
	T.eq(ALB.DEFAULTS.log_json, false)
	T.eq(ALB.DEFAULTS.log_color, false)
	T.eq(ALB.DEFAULTS.log_subsystems, "")
	T.eq(ALB.DEFAULTS.log_metrics, false)
end)

T.test("changing log_level through set_setting reconfigures the live gate", function()
	local L = ALB.logger
	ALB:set_setting("log_level", L.TRACE)
	T.truthy(L:on(L.SUB.nav, L.TRACE), "gate should admit TRACE after the setting change")
	ALB:set_setting("log_level", L.WARN)
	T.falsy(L:on(L.SUB.nav, L.INFO), "gate should drop INFO after the setting change")
	ALB:set_setting("log_level", L.INFO)
end)

T.test("changing log_subsystems through set_setting reconfigures the live filter", function()
	local L = ALB.logger
	ALB:set_setting("log_level", L.DEBUG)
	ALB:set_setting("log_subsystems", "nav")
	T.truthy(L:on(L.SUB.nav, L.DEBUG))
	T.falsy(L:on(L.SUB.scheduler, L.DEBUG))
	ALB:set_setting("log_subsystems", "")
	T.truthy(L:on(L.SUB.scheduler, L.DEBUG))
	ALB:set_setting("log_level", L.INFO)
end)

T.test("setting log_level to OFF hard-disables the logger", function()
	local L = ALB.logger
	ALB:set_setting("log_level", L.OFF)
	T.falsy(L.enabled)
	ALB:set_setting("log_level", L.INFO)
	T.truthy(L.enabled)
end)

T.test("diagnostics settings survive a save/load round-trip", function()
	ALB:set_setting("log_subsystems", "nav,jobs")
	ALB:set_setting("log_ring_size", 128)
	ALB.settings.log_subsystems = nil
	ALB.settings.log_ring_size = nil
	ALB:load_settings()
	T.eq(ALB.settings.log_subsystems, "nav,jobs")
	T.eq(ALB.settings.log_ring_size, 128)
	ALB:set_setting("log_subsystems", "")
end)
