-- Auto Loot Bots :: unit tests for presets and the statistics manager

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("config/presets.lua")
mock.load("managers/stats.lua")

local ALB = _G.AutoLootBots

--=== presets ================================================================

T.test("every preset only touches valid settings keys", function()
	for name, def in pairs(ALB.presets.defs) do
		for k in pairs(def) do
			T.truthy(ALB.DEFAULTS[k] ~= nil, "preset '" .. name .. "' sets unknown key '" .. tostring(k) .. "'")
		end
	end
end)

T.test("apply sets the preset's values", function()
	ALB.presets.apply("performance")
	T.eq(ALB.settings.scan_interval, 0.8)
	T.eq(ALB.settings.use_optimal_assignment, false)
	ALB.presets.apply("aggressive")
	T.eq(ALB.settings.w_value, 2.0)
	T.eq(ALB.settings.persistent_carry, true)
end)

T.test("apply returns false for an unknown preset", function()
	T.falsy(ALB.presets.apply("does_not_exist"))
end)

T.test("apply persists through set_setting (round-trips)", function()
	ALB.presets.apply("balanced")
	for k in pairs(ALB.settings) do ALB.settings[k] = nil end
	ALB:load_settings()
	T.eq(ALB.settings.scan_interval, 0.4)
	T.eq(ALB.settings.use_optimal_assignment, true)
end)

--=== stats ==================================================================

T.test("stats accumulates delivered count, value and per-bot from events", function()
	ALB.stats:on_start()
	ALB.events:emit("alb_delivered", { bot_key = "b1", value = 8000 })
	ALB.events:emit("alb_delivered", { bot_key = "b1", value = 2000 })
	ALB.events:emit("alb_delivered", { bot_key = "b2", value = 5000 })
	ALB.events:emit("bag_secured", { carry_id = "money" })
	ALB.events:emit("alb_staged", {})
	ALB.events:emit("alb_relay", {})
	local s = ALB.stats:snapshot()
	T.eq(s.delivered, 3)
	T.eq(s.value, 15000)
	T.eq(s.secured, 1)
	T.eq(s.staged, 1)
	T.eq(s.relays, 1)
	T.eq(s.contributing_bots, 2)
	ALB.stats:on_stop()
end)

T.test("stats counts successfully completed coordinator tasks by type", function()
	ALB.stats:on_start()
	ALB.events:emit("alb_task_done", { type = "drill_repair", reason = "done" })
	ALB.events:emit("alb_task_done", { type = "drill_repair", reason = "done" })
	ALB.events:emit("alb_task_done", { type = "ecm_deploy", reason = "done" })
	ALB.events:emit("alb_task_done", { type = "drill_repair", reason = "timeout" }) -- not a completion
	local s = ALB.stats:snapshot()
	T.eq(s.tasks_done, 3)
	T.eq(s.by_task.drill_repair, 2)
	T.eq(s.by_task.ecm_deploy, 1)
	ALB.stats:on_stop()
end)

T.test("stats report is a readable one-liner", function()
	ALB.stats:on_start()
	ALB.events:emit("alb_delivered", { bot_key = "b1", value = 1234 })
	local line = ALB.stats:report()
	T.truthy(line:find("delivered=1"))
	T.truthy(line:find("value=1234"))
	ALB.stats:on_stop()
end)
