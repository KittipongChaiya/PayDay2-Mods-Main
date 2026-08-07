-- Stacker And Collector :: headless test entry point
--
--   luajit tests/run_tests.lua     (native LuaJIT / Lua 5.1, from the mod dir)
--   python tests/run.py            (bundled LuaJIT 2.1 via lupa)
--
-- The mod root comes from __SNC_ROOT (set by run.py) or defaults to the current
-- directory. Exit status is non-zero on any failure for the native run; run.py
-- reads __SNC_FAILED.

local root = _G.__SNC_ROOT or "."
_G.__SNC_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")

mock.set_root(root)
mock.install_env()
mock.install_hooks()

_G.__SNC_mock = mock
_G.__SNC_T = T

io.write("Stacker And Collector :: headless test suite  (" .. tostring(_VERSION) .. (rawget(_G, "jit") and ", JIT" or "") .. ")\n")

local files = {
	"test_log.lua",
	"test_config.lua",
	"test_catalog.lua",
	"test_patch.lua",
	"test_hooks.lua",
	"test_behaviour.lua",
	"test_load_smoke.lua"
}

local coverage = _G.__SNC_COVERAGE and dofile(root .. "/tests/coverage.lua") or nil

if coverage then
	coverage.start(root)
end

for _, file in ipairs(files) do
	io.write("\n" .. file .. "\n")
	dofile(root .. "/tests/" .. file)
end

if coverage then
	coverage.stop()
end

local green = T.report()

if coverage then
	_G.__SNC_COVERED = coverage.report(root, {
		"init.lua",
		"log.lua",
		"config.lua",
		"catalog.lua",
		"patch.lua",
		"hooks.lua",
		"boot.lua"
	})
end

_G.__SNC_FAILED = T.failed

if not green and not _G.__SNC_NO_EXIT then
	os.exit(1)
end
