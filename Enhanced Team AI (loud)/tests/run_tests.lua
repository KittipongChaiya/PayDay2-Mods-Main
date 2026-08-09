-- Enhanced Team AI (loud) :: headless test entry point
--
-- Runs the offline unit suite for the mod's pure-logic modules. Usage:
--   luajit tests/run_tests.lua            (native LuaJIT/Lua 5.1, from the mod dir)
--   python tests/run.py                   (bundled LuaJIT 2.1 via lupa)
--
-- The runner discovers the mod root from __ETAL_ROOT (set by run.py) or defaults
-- to the current directory, loads the support libs, then each test file in the
-- order below -- foundational modules first, so a break in the spine is reported
-- before the fifty failures it causes further up.

local root = _G.__ETAL_ROOT or "."
_G.__ETAL_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__ETAL_mock = mock
_G.__ETAL_T = T

io.write("Enhanced Team AI (loud) :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

local files = {
	-- core spine
	"test_util.lua",
	"test_log.lua",
	"test_events.lua",
	"test_config.lua",
	"test_profiles.lua",
	"test_budget.lua",
	"test_blackboard.lua",
	-- the gate and the patch machinery
	"test_gate.lua",
	"test_patch.lua",
	-- world / analysis / command (pure)
	"test_geometry.lua",
	"test_roster.lua",
	"test_threats.lua",
	"test_threat_score.lua",
	"test_target_matrix.lua",
	"test_focus_fire.lua",
	"test_roles.lua",
	"test_commander.lua",
	-- engine adapters
	"test_priority.lua",
	"test_cadence.lua",
	"test_cover.lua",
	-- whole-mod invariants
	"test_controller.lua",
	"test_interop.lua",
	"test_determinism.lua",
	"test_boundaries.lua",
	"test_balance.lua",
	"test_overhead.lua",
	"test_load_smoke.lua",
	"test_menu_coverage.lua",
	"test_diagnostics.lua",
}

for _, f in ipairs(files) do
	local path = root .. "/tests/" .. f
	local fh = io.open(path, "r")
	if not fh then
		io.write("\n" .. f .. "\n")
		io.write("  FAIL  test file missing: " .. path .. "\n")
		T.failed = T.failed + 1
		T.failures[#T.failures + 1] = f .. "  ->  file missing"
	else
		fh:close()
		io.write("\n" .. f .. "\n")
		local chunk, err = loadfile(path)
		if not chunk then
			io.write("  FAIL  could not load: " .. tostring(err) .. "\n")
			T.failed = T.failed + 1
			T.failures[#T.failures + 1] = f .. "  ->  " .. tostring(err)
		else
			local ok, rerr = pcall(chunk)
			if not ok then
				io.write("  FAIL  error while running file: " .. tostring(rerr) .. "\n")
				T.failed = T.failed + 1
				T.failures[#T.failures + 1] = f .. "  ->  " .. tostring(rerr)
			end
		end
	end
end

local green = T.report()
_G.__ETAL_FAILED = T.failed

if not _G.__ETAL_NO_EXIT then
	os.exit(green and 0 or 1)
end
