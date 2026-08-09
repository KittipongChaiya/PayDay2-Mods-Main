-- Civilian Intelligence :: hook installation
--
-- The wiring, and nothing else. Every hook here:
--   * is feature-detected -- a class or method this game build does not have is
--     logged and skipped, never fatal;
--   * CHAINS rather than replaces. Only PreHook/PostHook are used, so other mods
--     hooking the same civilian logic still run, in either order, unaffected;
--   * is wrapped so nothing can escape into engine code. These bodies execute in the
--     middle of a civilian's detection pass; an error thrown here is a crash there.

local T = _G.__CI_T
local mock = _G.__CI_mock

local CI, H

local function stub() end

-- A globals table carrying the civilian AI surface the mod knows how to use.
local function game(missing)
	missing = missing or {}
	local g = {
		Hooks = mock.make_hooks(),
		GroupAIStateBase = { on_simulation_started = stub, on_simulation_ended = stub },
		CivilianLogicIdle = { on_alert = stub, _upd_detection = stub },
		CivilianLogicFlee = {
			enter = stub, on_alert = stub, schedule_run_away_clbk = stub,
		},
		CivilianLogicSurrender = { on_alert = stub, _delayed_intimidate_clbk = stub },
		EnemyManager = { reschedule_delayed_clbk = stub },
	}
	for _, path in ipairs(missing) do
		local cls, method = path:match("([^%.]+)%.?(.*)")
		if method == "" then g[cls] = nil elseif g[cls] then g[cls][method] = nil end
	end
	return g
end

local function boot()
	mock.install_engine()
	CI = mock.fresh_ci()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "config/profiles.lua", "core/rng.lua",
		"core/capabilities.lua", "core/budget.lua",
		"mind/memory.lua", "mind/persona.lua", "mind/appraisal.lua", "mind/decide.lua",
		"runtime/percept.lua", "runtime/registry.lua", "runtime/controller.lua",
		"runtime/actuator.lua", "runtime/submission.lua", "runtime/hooks.lua",
	}) do mock.load(m) end
	CI.config.reset()
	H = CI.hooks
	H.reset()
	return H
end

local function install_all(g)
	H.install_lifecycle(g)
	H.install_civilian(g)
end

--============================================================================
-- what gets installed
--============================================================================

T.test("a complete game build gets every hook", function()
	boot()
	local g = game()
	install_all(g)
	for _, id in ipairs(H.IDS) do
		T.truthy(g.Hooks.installed(id), "hook '" .. id .. "' was not installed")
	end
end)

T.test("every installed hook is listed in IDS", function()
	-- A hook added without an entry here would escape every test below, which is
	-- exactly the hook most likely to be the one that breaks something.
	boot()
	local g = game()
	install_all(g)
	local declared = {}
	for _, id in ipairs(H.IDS) do declared[id] = true end
	for _, id in ipairs(g.Hooks._order) do
		T.truthy(declared[id], "hook '" .. id .. "' is installed but not declared in IDS")
	end
end)

T.test("the mod only ever chains -- it never overrides a vanilla function", function()
	-- This is the whole of the mod's compatibility story. An override would silently
	-- disable every other mod that hooks the same civilian logic.
	boot()
	local g = game()
	install_all(g)
	for _, id in ipairs(g.Hooks._order) do
		local kind = g.Hooks.kind_of(id)
		T.truthy(kind == "pre" or kind == "post", "hook '" .. id .. "' is a " .. tostring(kind))
	end
end)

T.test("installation is idempotent -- both entry points may run in either order", function()
	boot()
	local g = game()
	T.truthy(H.install_civilian(g), "the first call installs")
	local count = g.Hooks.count()
	T.falsy(H.install_civilian(g), "the second reports that it did nothing")
	T.eq(g.Hooks.count(), count, "and installed nothing")
end)

--============================================================================
-- degradation
--============================================================================

T.test("without a hook surface nothing is installed and nothing raises", function()
	boot()
	local g = game()
	g.Hooks = nil
	T.truthy(pcall(function() install_all(g) end), "a build with no BLT must not raise")
end)

T.test("a missing class costs its hooks and nothing else", function()
	boot()
	local g = game({ "CivilianLogicSurrender" })
	install_all(g)
	T.truthy(g.Hooks.installed("CI_IdleAlertPre"), "unrelated hooks still install")
	T.falsy(g.Hooks.installed("CI_SurrenderAlertPre"), "the missing class's hooks are skipped")
end)

T.test("a missing method costs exactly that hook", function()
	boot()
	local g = game({ "CivilianLogicSurrender._delayed_intimidate_clbk" })
	install_all(g)
	T.falsy(g.Hooks.installed("CI_IntimidatePre"), "the compliance bracket is skipped")
	T.falsy(g.Hooks.installed("CI_IntimidatePost"), "both halves of it")
	T.truthy(g.Hooks.installed("CI_SurrenderAlertPre"), "the others are unaffected")
end)

T.test("both flee.enter hooks install, and each lands on its own side", function()
	-- Lever 4 must run before enter calls schedule_run_away_clbk; lever 2 must run
	-- after enter has registered the call-police callback it delays.
	boot()
	local g = game()
	install_all(g)
	T.eq(g.Hooks.kind_of("CI_FleeEnterPre"), "pre", "the evacuation shift is a pre hook")
	T.eq(g.Hooks.kind_of("CI_FleeEnterPost"), "post", "the reporting delay is a post hook")
end)

T.test("with no civilian logic at all the mod stands down", function()
	boot()
	local g = game({ "CivilianLogicIdle", "CivilianLogicFlee", "CivilianLogicSurrender" })
	T.falsy(H.install_civilian(g), "there is nothing worth installing")
end)

T.test("a garbage globals table is refused rather than indexed", function()
	boot()
	for _, bad in ipairs({ 12, "globals" }) do
		T.truthy(pcall(function() H.install_civilian(bad) end), "a " .. type(bad) .. " must not raise")
	end
	T.falsy(H.install_civilian(nil), "nil installs nothing")
end)

--============================================================================
-- the bodies -- what happens when the engine calls them
--============================================================================

T.test("an alert reaching a civilian is observed", function()
	boot()
	local g = game()
	install_all(g)
	CI.controller.on_simulation_started()

	local data = mock.logic_data({ key = "u1" })
	g.Hooks.call("CI_IdleAlertPre", data, mock.alert("bullet", { 1, 2, 3 }, { _dead = false }))
	T.neq(CI.registry.get("u1"), nil, "the civilian now remembers something")
end)

T.test("every alert-carrying logic feeds the same memory", function()
	boot()
	local g = game()
	install_all(g)
	CI.controller.on_simulation_started()

	for _, id in ipairs({ "CI_IdleAlertPre", "CI_FleeAlertPre", "CI_SurrenderAlertPre" }) do
		local key = "u_" .. id
		g.Hooks.call(id, mock.logic_data({ key = key }), mock.alert("bullet", { 1, 2, 3 }, { _dead = false }))
		T.neq(CI.registry.get(key), nil, id .. " must observe the alert")
	end
end)

T.test("flee.enter delays the police call vanilla just scheduled", function()
	boot()
	local g = game()
	install_all(g)
	CI.controller.on_simulation_started()

	local data = mock.logic_data({ key = "u1" })
	g.Hooks.call("CI_IdleAlertPre", data, mock.alert("bullet", { 1, 2, 3 }, { _dead = false }))

	-- vanilla, civilianlogicflee.lua:95-101
	data.internal_data = {
		call_police_clbk_id = "civ_call_police_u1",
		delayed_clbks = { civ_call_police_u1 = true },
	}
	local em = { _delayed_clbks = { { "civ_call_police_u1", 300, function() end } } }
	function em:reschedule_delayed_clbk(id, t)
		for _, c in ipairs(self._delayed_clbks) do
			if c[1] == id then c[2] = t return end
		end
	end
	_G.managers.enemy = em

	g.Hooks.call("CI_FleeEnterPost", data)
	T.gt(em._delayed_clbks[1][2], 300, "the call was pushed later")
end)

T.test("a heist boundary resets the mod through the lifecycle hooks", function()
	boot()
	local g = game()
	install_all(g)
	g.Hooks.call("CI_SimStarted")
	g.Hooks.call("CI_IdleAlertPre", mock.logic_data({ key = "u1" }), mock.alert("bullet", { 1 }, { _dead = false }))
	T.gt(CI.registry.count(), 0, "there is state")
	g.Hooks.call("CI_SimEnded")
	T.eq(CI.registry.count(), 0, "and the heist ending clears it")
end)

T.test("no hook body can let an error escape into engine code", function()
	-- The single most important property of this file. These bodies run inside a
	-- civilian's detection pass; anything that propagates is a crash, not a bug.
	boot()
	local g = game()
	install_all(g)
	CI.controller.on_simulation_started()

	for _, id in ipairs(H.IDS) do
		for _, args in ipairs({ { nil, nil }, { 12, "x" }, { {}, {} }, { "a", "b" } }) do
			T.truthy(pcall(function() g.Hooks.call(id, args[1], args[2]) end),
				"hook '" .. id .. "' let an error escape")
		end
	end
end)

T.test("a hook body still cannot escape when the mod itself is broken", function()
	-- A half-loaded mod must degrade to vanilla, not take the game with it.
	boot()
	local g = game()
	install_all(g)
	CI.controller = nil
	for _, id in ipairs(H.IDS) do
		T.truthy(pcall(function() g.Hooks.call(id, mock.logic_data(), mock.alert("bullet", { 1 }, { _dead = false })) end),
			"hook '" .. id .. "' raised with the controller missing")
	end
end)
