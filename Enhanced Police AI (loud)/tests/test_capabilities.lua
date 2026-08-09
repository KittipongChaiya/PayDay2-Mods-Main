-- Enhanced Police AI :: runtime feature detection
--
-- Everything the mod does rests on vanilla methods existing. A game update, a
-- different GroupAI state, or another mod replacing one of them must cost exactly
-- the subsystem that needed it -- never a crash, and never a subsystem that
-- installs against a method it cannot reach.
--
-- probe() is pure: it inspects a globals-like table, so the whole matrix is
-- verified headless.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	mock.load("core/capabilities.lua")
	return _G.EnhancedPoliceAI.capabilities
end

-- A globals table with everything present.
local function full_globals()
	return {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
end

T.test("a complete game build enables every subsystem", function()
	local CAP = fresh()
	local probe = CAP.probe(full_globals())

	T.truthy(probe.ok, "the probe reports the mod is installable")
	T.truthy(probe.hooks, "both hook kinds were found")
	for name, available in pairs(probe.subsystems) do
		T.truthy(available, name .. " is available on a complete build")
	end
end)

T.test("without the Hooks surface nothing at all is claimed", function()
	local CAP = fresh()
	local g = full_globals()
	g.Hooks = nil

	local probe = CAP.probe(g)

	T.falsy(probe.hooks)
	T.falsy(probe.ok, "nothing is installable without hooks")
	for name, available in pairs(probe.subsystems) do
		T.falsy(available, name .. " is not claimed without a hook surface")
	end
end)

T.test("a hook surface missing PostHook is not a usable hook surface", function()
	local CAP = fresh()
	local g = full_globals()
	g.Hooks.PostHook = nil

	T.falsy(CAP.probe(g).hooks, "both kinds are required")
end)

T.test("the assault cycle is the subsystem the mod cannot run without", function()
	local CAP = fresh()
	local g = full_globals()
	g.GroupAIStateBesiege._set_assault_objective_to_group = nil

	local probe = CAP.probe(g)

	T.falsy(probe.subsystems.cycle, "the cycle needs the group decision function")
	T.falsy(probe.ok, "and without the cycle there is nothing worth installing")
end)

T.test("a missing optional method costs exactly its own subsystem", function()
	local CAP = fresh()
	local g = full_globals()
	g.GroupAIStateBesiege._chk_group_use_flash_grenade = nil

	local probe = CAP.probe(g)

	T.falsy(probe.subsystems.suppression, "suppression needs both grenade checks")
	T.truthy(probe.subsystems.cycle, "the cycle is unaffected")
	T.truthy(probe.subsystems.regroup, "so is regroup")
	T.truthy(probe.ok, "the mod still installs")
end)

T.test("regroup needs the vanilla retire path and nothing else", function()
	local CAP = fresh()
	local g = full_globals()
	g.GroupAIStateBesiege._assign_group_to_retire = nil

	local probe = CAP.probe(g)

	T.falsy(probe.subsystems.regroup)
	T.truthy(probe.subsystems.suppression, "unrelated subsystems are unaffected")
end)

T.test("the lifecycle subsystem needs GroupAIStateBase", function()
	local CAP = fresh()
	local g = full_globals()
	g.GroupAIStateBase = nil

	local probe = CAP.probe(g)

	T.falsy(probe.subsystems.session)
	T.truthy(probe.subsystems.cycle, "the assault cycle does not depend on it")
end)

T.test("a probe of nothing is a clean no", function()
	local CAP = fresh()
	for _, bad in ipairs({ "not a table", 7 }) do
		local probe = CAP.probe(bad)
		T.falsy(probe.ok)
		T.eq(type(probe.subsystems), "table", "the shape is stable even for junk input")
	end
	T.falsy(CAP.probe(nil).ok)
end)

T.test("every requirement row names a real subsystem the hooks can install", function()
	local CAP = fresh()
	for name, reqs in pairs(CAP.REQUIREMENTS) do
		T.truthy(#reqs > 0, name .. " declares at least one requirement")
		for _, req in ipairs(reqs) do
			T.eq(type(req[1]), "string", name .. " names a class")
			T.eq(type(req[2]), "string", name .. " names a method")
		end
	end
end)

T.test("a disabled subsystem is reported unavailable regardless of the game build", function()
	local CAP = fresh()
	_G.EnhancedPoliceAI.config.set("suppression", false)

	local probe = CAP.probe(full_globals())

	T.falsy(probe.subsystems.suppression, "a user-disabled subsystem is not installed")
	T.truthy(probe.subsystems.cycle)
end)

T.test("the master switch is not consulted at probe time", function()
	local CAP = fresh()
	_G.EnhancedPoliceAI.config.set("enabled", false)

	local probe = CAP.probe(full_globals())

	-- probe() runs once per game launch. Refusing to install here would make the
	-- switch one-way: re-enabling in the menu could not take effect until a full
	-- restart. The runtime gate keeps a disabled mod completely dormant instead,
	-- which test_gate and test_dormancy both assert.
	T.truthy(probe.ok, "hooks still install, so the switch stays reversible")
end)
