-- Enhanced Police AI :: bootstrap smoke test
--
-- init.lua is the one place where a syntax error or a bad require order takes the
-- whole mod down in-game with no useful message. This runs the real bootstrap
-- against the engine stand-in and asserts that every module it lists actually
-- loaded -- a module that fails is reported, never fatal, so the count is the
-- only thing that catches a silently skipped file.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

T.test("init loads every declared module without a failure", function()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"

	dofile(root .. "/lua/init.lua")
	local EPA = _G.EnhancedPoliceAI

	T.truthy(EPA._loaded, "the bootstrap completed")
	T.truthy(#EPA.MODULES > 0, "the module list is not empty")
	T.eq(EPA._load_failures, 0,
		"a module failed to load: " .. table.concat(EPA._load_failed_names or {}, ", "))
	T.eq(EPA._load_count, #EPA.MODULES, "every declared module loaded")
end)

T.test("the bootstrap is idempotent", function()
	local EPA = _G.EnhancedPoliceAI
	local first = EPA._load_count
	EPA.config.set("aggression", 0.42)

	dofile(root .. "/lua/init.lua")

	T.eq(_G.EnhancedPoliceAI, EPA, "the namespace is not replaced on a second load")
	T.eq(EPA._load_count, first, "modules are not loaded twice")
	T.eq(EPA.config.get("aggression"), 0.42, "live state survives a second bootstrap")
end)

T.test("a module that fails to load is survivable, not fatal", function()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"
	local EPA = _G.EnhancedPoliceAI
	EPA.MODULES_OVERRIDE = { "log.lua", "core/does_not_exist.lua", "core/util.lua" }

	local ok = pcall(dofile, root .. "/lua/init.lua")

	T.truthy(ok, "a missing module does not abort the bootstrap")
	T.eq(EPA._load_failures, 1, "the failure is counted")
	T.truthy(EPA.util, "the modules after the failure still loaded")
end)

T.test("the mod exposes its public entry points", function()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")
	local EPA = _G.EnhancedPoliceAI

	T.eq(type(EPA.selftest), "function", "selftest is callable from the console")
	T.eq(type(EPA.config.get), "function")
	T.eq(type(EPA.config.set), "function")
	T.eq(type(EPA.hooks.install), "function")
end)
