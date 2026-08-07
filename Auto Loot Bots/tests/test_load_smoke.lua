-- Auto Loot Bots :: full-mod load smoke test
--
-- Loads the whole mod through init.lua exactly as the game would (via ModPath),
-- so every module -- v2 primitives and the v3 core -- is compiled and its
-- load-time code runs in dependency order. This is the regression guard that the
-- Phase 0 wiring did not break the in-game boot path or module load order.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
-- init.lua resolves modules from ModPath; point it at the mod root.
_G.ModPath = _G.__ALB_ROOT .. "/"

T.test("init.lua loads the entire mod without error", function()
	local chunk, err = loadfile(_G.ModPath .. "lua/init.lua")
	T.truthy(chunk, "init.lua failed to compile: " .. tostring(err))
	chunk()
	local ALB = _G.AutoLootBots
	T.truthy(ALB._loaded, "mod did not finish loading")
end)

T.test("v3 core framework is present after load", function()
	local ALB = _G.AutoLootBots
	T.truthy(ALB.events and ALB.events.emit, "event bus missing")
	T.truthy(ALB.registry and ALB.registry.register, "registry missing")
	T.truthy(ALB.Manager and ALB.Manager.new, "manager base missing")
	T.truthy(ALB.hooks and ALB.hooks.install, "hooks module missing")
end)

T.test("v2 primitives are preserved after load", function()
	local ALB = _G.AutoLootBots
	for _, name in ipairs({ "log", "util", "bags", "bots", "nav", "destinations",
		"assignment", "jobs", "deposit", "scheduler", "relay", "priorities",
		"profiler", "debug", "controller" }) do
		T.truthy(ALB[name] ~= nil, "missing v2 subsystem: " .. name)
	end
end)

T.test("all v3 managers are registered after load", function()
	local ALB = _G.AutoLootBots
	for _, name in ipairs({ "mission_analysis", "navigation", "reservation",
		"task_scheduler", "behavior", "delivery", "stats" }) do
		T.truthy(ALB.registry:get(name), "manager not registered: " .. name)
	end
end)

T.test("v4 core spine is present and the coordinator is registered after load", function()
	local ALB = _G.AutoLootBots
	T.truthy(ALB.blackboard and ALB.blackboard.claim, "blackboard missing")
	T.truthy(ALB.capabilities and ALB.capabilities.detect, "capabilities missing")
	T.truthy(ALB.sync and ALB.sync.broadcast, "sync wrapper missing")
	T.truthy(ALB.tasks and ALB.tasks.register_type, "task registry missing")
	T.truthy(ALB.coordinator and ALB.coordinator.plan, "coordinator missing")
	T.truthy(ALB.registry:get("coordinator"), "coordinator not registered")
	T.truthy(ALB.threat and ALB.threat.danger_at, "threat manager missing")
	T.truthy(ALB.registry:get("threat"), "threat not registered")
	T.truthy(ALB.combat and ALB.combat.pick_cover, "combat core missing")
	T.truthy(ALB.behavior._by_id.hold_cover, "hold_cover behaviour not registered")
	T.truthy(ALB.behavior._by_id.regroup, "regroup behaviour not registered")
	T.truthy(ALB.drills and ALB.drills.needs_attention, "drills manager missing")
	T.truthy(ALB.registry:get("drills"), "drills not registered")
	T.truthy(ALB.interaction:definition("drill_repair"), "drill_repair definition not registered")
	T.truthy(ALB.ecm and ALB.ecm.should_place, "ecm core missing")
	T.truthy(ALB.registry:get("ecm"), "ecm manager not registered")
	T.truthy(ALB.interaction:definition("ecm_deploy"), "ecm_deploy definition not registered")
	T.truthy(ALB.registry:get("interaction"), "interaction driver not registered")
	-- Both mission-object jobs now run on the interaction driver, so the
	-- coordinator has no task types at all. It stays loaded and registered as the
	-- general optimal-matching framework for whatever registers next.
	T.eq(ALB.tasks:count(), 0, "no coordinator task types remain")
end)

T.test("the coordinator does no work on a clean load (opt-in task types off)", function()
	local ALB = _G.AutoLootBots
	-- The drill task type registers at load, but drill_management is off by default,
	-- so it contributes no candidates and the coordinator assigns nothing.
	T.falsy(ALB.settings.drill_management)
	T.eq(ALB.coordinator:tick(0), 0)
end)

T.test("presets, planner and self-test are present after load", function()
	local ALB = _G.AutoLootBots
	T.truthy(ALB.presets and ALB.presets.apply, "presets missing")
	T.truthy(ALB.solver and ALB.solver.min_cost_assign, "solver missing")
	T.truthy(ALB.cost_model and ALB.staging and ALB.redistribution, "logistics planners missing")
	T.truthy(type(ALB.self_test) == "function", "self_test missing")
end)

T.test("self_test passes on a freshly loaded mod", function()
	local ALB = _G.AutoLootBots
	-- Managers are registered but not started; self_test only reads state, so a
	-- clean load should satisfy every invariant.
	local ok, results = ALB:self_test()
	local failed = {}
	for _, r in ipairs(results or {}) do
		if not r.ok then
			failed[#failed + 1] = r.name .. " (" .. tostring(r.detail) .. ")"
		end
	end
	T.truthy(ok, "self_test reported failures on a clean load: " ..
		table.concat(failed, "; "))
end)

--== v4.1 diagnostics layer ==================================================

T.test("the diagnostics layer is present after a full load", function()
	local ALB = _G.AutoLootBots
	for _, m in ipairs({ "logger", "log_format", "log_sinks" }) do
		T.truthy(ALB[m], "missing diagnostics module: " .. m)
	end
end)

T.test("a default load attaches only the console and flight-recorder sinks", function()
	local ALB = _G.AutoLootBots
	local L = ALB.logger
	T.truthy(L:has_sink("console"), "console must always be attached")
	T.truthy(L:has_sink("ring"), "the flight recorder is on by default")
	T.falsy(L:has_sink("file"), "a default install must not open a log file")
	T.falsy(L:has_sink("json"), "a default install must not open a json log")
end)

T.test("the legacy logger API survives a full load", function()
	local ALB = _G.AutoLootBots
	T.eq(ALB.log.DEBUG, 4)
	T.eq(ALB.log:level(), ALB.settings.log_level)
	ALB.log:info("smoke test line")
	local tail = ALB.log_sinks:tail(1)
	T.eq(#tail, 1)
	T.truthy(tail[1].msg:find("smoke test line", 1, true))
end)
