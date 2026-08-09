-- Civilian Intelligence :: headless test entry point
--
-- Runs the offline unit suite for the mod's pure-logic and adapter modules. Usage:
--   luajit tests/run_tests.lua            (native LuaJIT/Lua 5.1, from the mod dir)
--   python tests/run.py                   (bundled LuaJIT 2.1 via lupa)
--   python tests/run.py test_memory       (one file, for a red/green cycle)
--
-- The runner discovers the mod root from __CI_ROOT (set by run.py) or defaults to
-- the current directory, loads the support libs, then each test file in order.
-- Exit status is non-zero on any failure (native run); run.py reads __CI_FAILED.

local root = _G.__CI_ROOT or "."
_G.__CI_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__CI_mock = mock
_G.__CI_T = T

io.write("Civilian Intelligence :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

-- Ordered so foundational modules are exercised before the ones built on them.
local files = {
	"test_log.lua",
	"test_util.lua",
	"test_memory.lua",
	"test_persona.lua",
	"test_appraisal.lua",
	"test_decide.lua",
	"test_budget.lua",
	"test_registry.lua",
	"test_percept.lua",
	"test_controller.lua",
	"test_actuator.lua",
	"test_hooks.lua",
	"test_vanilla_sequences.lua",
	"test_rng.lua",
	"test_config.lua",
	"test_profiles.lua",
	"test_capabilities.lua",
	"test_boundary.lua",
	"test_menu_coverage.lua",
	"test_version.lua",
	"test_load_smoke.lua",
}

-- A single test file may be restricted with __CI_ONLY (a substring match), which
-- is how a red/green cycle is run against one module without the whole suite.
local only = _G.__CI_ONLY

for _, f in ipairs(files) do
	if not only or f:find(only, 1, true) then
		io.write("\n[" .. f .. "]\n")
		-- A missing or unloadable test file is recorded as a failure rather than
		-- aborting the run: the suite must always reach T.report(), so a partially
		-- built tree still reports every result it does have.
		local chunk, load_err = loadfile(root .. "/tests/" .. f)
		if not chunk then
			T.test(f .. " (load)", function() error(tostring(load_err), 0) end)
		else
			local ok, run_err = pcall(chunk)
			if not ok then
				T.test(f .. " (run)", function() error(tostring(run_err), 0) end)
			end
		end
	end
end

local ok = T.report()
_G.__CI_FAILED = T.failed
if not _G.__CI_NO_EXIT then
	os.exit(ok and 0 or 1)
end
