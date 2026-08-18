-- Adaptive Assault Director :: headless test entry point
--   luajit tests/run_tests.lua       (from the AdaptiveAssaultDirector/ dir)
--   python tests/run.py              (bundled LuaJIT via lupa)

local root = _G.__AAD_ROOT or "."
_G.__AAD_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__AAD_mock = mock
_G.__AAD_T = T

io.write("Adaptive Assault Director :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

-- Ordered so foundational modules run before the ones built on them.
-- Later tasks APPEND to this list.
local files = {
	"test_util.lua",
	"test_log.lua",
	"test_config.lua",
	"test_tension_pressure.lua",
	"test_tension_zone.lua",
	"test_levers.lua",
	"test_snapshot.lua",
	"test_controller.lua",
	"test_hooks.lua",
	"test_load_smoke.lua", "test_no_globals.lua",
	"test_menu_coverage.lua",
	"test_design_laws.lua",
	"test_selftest.lua",
	"test_integration.lua",
	"test_scenarios.lua",
}

local only = _G.__AAD_ONLY

for _, f in ipairs(files) do
	if not only or f:find(only, 1, true) then
		io.write(f .. "\n")
		dofile(root .. "/tests/" .. f)
	end
end

local green = T.report()
_G.__AAD_FAILED = not green

if not green and os and os.exit then
	os.exit(1)
end
