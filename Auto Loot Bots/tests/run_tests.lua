-- Auto Loot Bots :: headless test entry point
--
-- Runs the offline unit suite for the mod's pure-logic modules. Usage:
--   luajit tests/run_tests.lua            (native LuaJIT/Lua 5.1, from the mod dir)
--   python tests/run.py                   (bundled LuaJIT 2.1 via lupa)
--
-- The runner discovers the mod root from __ALB_ROOT (set by run.py) or defaults
-- to the current directory, loads the support libs, then each test_*.lua file.
-- Exit status is non-zero on any failure (native run); run.py reads __ALB_FAILED.

local root = _G.__ALB_ROOT or "."
_G.__ALB_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__ALB_mock = mock
_G.__ALB_T = T

io.write("Auto Loot Bots :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

-- Ordered so foundational modules are exercised first.
local files = {
	"test_log_core.lua",
	"test_log_sinks.lua",
	"test_log_context.lua",
	"test_log_tap.lua",
	"test_log_probes.lua",
	"test_log_metrics.lua",
	"test_watchdog.lua",
	"test_log_commands.lua",
	"test_events.lua",
	"test_registry.lua",
	"test_blackboard.lua",
	"test_suspension.lua",
	"test_rng.lua",
	"test_capabilities.lua",
	"test_sync.lua",
	"test_config.lua",
	"test_version.lua",
	"test_menu_coverage.lua",
	"test_sensors.lua",
	"test_mission_analysis.lua",
	"test_navigation.lua",
	"test_assignment_solver.lua",
	"test_planning.lua",
	"test_interaction_fsm.lua",
	"test_interaction.lua",
	"test_recovery.lua",
	"test_api.lua",
	"test_provider_lifecycle.lua",
	"test_provider_registry.lua",
	"test_provider_health.lua",
	"test_provider_detect.lua",
	"test_combat_bridge.lua",
	"test_provider_failure.lua",
	"test_crew_brain.lua",
	"test_targeting.lua",
	"test_combat_positioning.lua",
	"test_contract_boundary.lua",
	"test_combat_invariant.lua",
	"test_tasks.lua",
	"test_task_lifecycle.lua",
	"test_coordinator.lua",
	"test_danger.lua",
	"test_threat.lua",
	"test_world_model.lua",
	"test_influence.lua",
	"test_visibility.lua",
	"test_intent.lua",
	"test_bt.lua",
	"test_htn.lua",
	"test_mission_plan.lua",
	"test_arbiter.lua",
	"test_teamwork.lua",
	"test_engine_key_safety.lua",
	"test_persona.lua",
	"test_human_gate.lua",
	"test_behavior_human.lua",
	"test_placement.lua",
	"test_survival.lua",
	"test_combat.lua",
	"test_drills.lua",
	"test_ecm.lua",
	"test_behavior.lua",
	"test_behavior_ctx.lua",
	"test_logistics.lua",
	"test_presets_stats.lua",
	"test_load_smoke.lua",
	"test_log_overhead.lua",
}

for _, f in ipairs(files) do
	io.write("\n[" .. f .. "]\n")
	dofile(root .. "/tests/" .. f)
end

local ok = T.report()
_G.__ALB_FAILED = T.failed
if not _G.__ALB_NO_EXIT then
	os.exit(ok and 0 or 1)
end
