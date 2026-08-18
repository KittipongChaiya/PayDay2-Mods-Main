-- Objective Intelligence Highlight :: headless test entry point
--
-- Runs the offline unit suite for the mod's pure-logic modules. Usage:
--   luajit tests/run_tests.lua      (native LuaJIT/Lua 5.1, from the mod directory)
--   python tests/run.py             (bundled LuaJIT 2.1 via lupa)
--
-- The runner discovers the mod root from __OIH_ROOT (set by run.py) or defaults
-- to the current directory, loads the support libraries, then each test file in
-- dependency order. Exit status is non-zero on any failure for the native run;
-- run.py reads __OIH_FAILED instead.

local root = _G.__OIH_ROOT or "."
_G.__OIH_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__OIH_mock = mock
_G.__OIH_T = T

io.write("Objective Intelligence Highlight :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

-- Ordered so foundational modules are exercised before their dependents.
local files = {
	"test_guard.lua",
	"test_log.lua",
	"test_config.lua",
	"test_events.lua",
	"test_graph.lua",
	"test_reachability.lua",
	"test_state.lua",
	"test_classify_interaction.lua",
	"test_classify_category.lua",
	"test_visibility.lua",
	"test_registry.lua",
	"test_adapters.lua",
	"test_palette.lua",
	"test_contour.lua",
	"test_waypoint.lua",
	"test_presenter.lua",
	"test_hooks.lua",
	"test_lifecycle.lua",
	"test_localization.lua",
	"test_menu_coverage.lua",
	"test_load_smoke.lua",
}

-- Optional filter for iterating on one area: a comma-separated list of test file
-- names, e.g. OIH_ONLY=test_graph.lua,test_reachability.lua python tests/run.py
local only
if _G.__OIH_ONLY and _G.__OIH_ONLY ~= "" then
	only = {}
	for name in tostring(_G.__OIH_ONLY):gmatch("[^,%s]+") do only[name] = true end
end

for _, f in ipairs(files) do
	if not only or only[f] then
		io.write("\n[" .. f .. "]\n")
		dofile(root .. "/tests/" .. f)
	end
end

local ok = T.report()
_G.__OIH_FAILED = T.failed
if not _G.__OIH_NO_EXIT then
	os.exit(ok and 0 or 1)
end
