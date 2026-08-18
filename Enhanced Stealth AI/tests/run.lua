-- Enhanced Stealth AI -- test runner.
--
-- Headless:  luajit tests/run.lua        (from the mod root)
-- In game:   set _G.ESAI_TEST_ROOT = ModPath then dofile this file; results go
--            to the SuperBLT log.
--
-- Loads the REAL production modules and the REAL hook bodies against stubs, so
-- a green run means the shipped code behaves, not a parallel implementation.

local root = _G.ESAI_TEST_ROOT or "./"

local T = {
	passed = 0,
	failed = 0,
	failures = {},
	section = "?"
}

local function emit(msg)
	if _G.log then
		_G.log(msg)
	else
		print(msg)
	end
end

function T.begin(name)
	T.section = name
end

function T.ok(cond, msg)
	if cond then
		T.passed = T.passed + 1
	else
		T.failed = T.failed + 1

		table.insert(T.failures, string.format("[%s] %s", T.section, msg))
	end
end

function T.eq(actual, expected, msg)
	local pass = actual == expected

	T.ok(pass, string.format("%s (expected %s, got %s)", msg, tostring(expected), tostring(actual)))
end

function T.near(actual, expected, tol, msg)
	local pass = type(actual) == "number" and math.abs(actual - expected) <= tol

	T.ok(pass, string.format("%s (expected ~%s, got %s)", msg, tostring(expected), tostring(actual)))
end

-- ---------------------------------------------------------------------------
-- Environment
-- ---------------------------------------------------------------------------

local M = dofile(root .. "tests/support/mock_game.lua")

_G.ModPath = root

_G.EnhancedStealthAI = {
	mod_path = root
}

dofile(root .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI.enabled then
	emit("FATAL: mod failed to boot under the test harness")

	return
end

-- Load the hook files so their bodies are captured for direct invocation.
dofile(root .. "lua/hooks/coplogicidle.lua")
dofile(root .. "lua/hooks/copbrain.lua")
dofile(root .. "lua/hooks/securitycamera.lua")
dofile(root .. "lua/hooks/groupaistate.lua")

-- ---------------------------------------------------------------------------
-- Suites
-- ---------------------------------------------------------------------------

local suites = {
	"test_profiles",
	"test_fairness",
	"test_board",
	"test_dispatch",
	"test_lost_contact",
	"test_camera_handoff",
	"test_menu_binding"
}

for _, name in ipairs(suites) do
	M.reset()
	ESAI.Config:load()
	ESAI.Board:disarm()

	T.begin(name)

	local suite = dofile(root .. "tests/" .. name .. ".lua")

	suite(T, M, ESAI)
end

-- ---------------------------------------------------------------------------
-- Report
-- ---------------------------------------------------------------------------

emit("")
emit("================ Enhanced Stealth AI test run ================")

for _, f in ipairs(T.failures) do
	emit("  FAIL  " .. f)
end

emit(string.format("  %d passed, %d failed", T.passed, T.failed))
emit("==============================================================")

-- Result is published as a global so an embedding host can read it. os.exit is
-- only used for a genuine standalone CLI run, and only when asked for, because
-- it tears down the whole process before any host can flush its output.
_G.ESAI_TEST_PASSED = T.passed
_G.ESAI_TEST_FAILED = T.failed

if T.failed > 0 and _G.ESAI_TEST_ALLOW_EXIT then
	os.exit(1)
end
