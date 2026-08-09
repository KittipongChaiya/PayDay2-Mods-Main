-- Dynamic Negotiation System :: headless test entry point
--
-- Runs the offline unit suite for the mod's pure-logic and adapter modules. Usage:
--   luajit tests/run_tests.lua            (native LuaJIT/Lua 5.1, from the mod dir)
--   python tests/run.py                   (bundled LuaJIT 2.1 via lupa)
--
-- The runner discovers the mod root from __DNS_ROOT (set by run.py) or defaults to
-- the current directory, loads the support libs, then each test file in order.
-- Exit status is non-zero on any failure (native run); run.py reads __DNS_FAILED.

local root = _G.__DNS_ROOT or "."
_G.__DNS_ROOT = root

local mock = dofile(root .. "/tests/support/mock_game.lua")
local T = dofile(root .. "/tests/support/assert.lua")
mock.set_root(root)
_G.__DNS_mock = mock
_G.__DNS_T = T

io.write("Dynamic Negotiation System :: headless test suite  (" .. tostring(_VERSION) ..
	(rawget(_G, "jit") and ", JIT" or "") .. ")\n")

-- Ordered so foundational modules are exercised before the ones built on them.
local files = {
	"test_util.lua",
	"test_config.lua",
	"test_weights.lua",
	"test_value.lua",
	"test_policy.lua",
	"test_session.lua",
	"test_snapshot.lua",
	"test_capabilities.lua",
	"test_levers.lua",
	"test_trade_lever.lua",
	"test_hooks.lua",
	"test_fallback.lua",
	"test_boundary.lua",
	"test_determinism.lua",
	"test_menu_coverage.lua",
	"test_version.lua",
	"test_load_smoke.lua",
}

-- A single test file may be restricted with __DNS_ONLY (a substring match), which
-- is how a red/green cycle is run against one module without the whole suite.
local only = _G.__DNS_ONLY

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
_G.__DNS_FAILED = T.failed
if not _G.__DNS_NO_EXIT then
	os.exit(ok and 0 or 1)
end
