-- Enhanced Police AI :: hook installation
--
-- The compatibility promise lives here: only PreHook and PostHook, never a
-- replacement, so a mod that hooks the same method keeps working whichever order
-- the two install in. The Hooks stand-in used by these tests really does wrap the
-- class method, so "the original still runs" is an assertion about behaviour
-- rather than about bookkeeping.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "core/capabilities.lua",
		"core/budget.lua", "core/session.lua", "tactics/threat.lua", "tactics/roles.lua",
		"tactics/regroup.lua", "tactics/coordination.lua", "tactics/pacing.lua",
		"tactics/suppression.lua", "tactics/plan.lua", "runtime/snapshot.lua",
		"runtime/tactics_map.lua", "runtime/shaping.lua", "runtime/controller.lua",
		"runtime/hooks.lua",
	}) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function globals()
	return {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
end

T.test("every declared hook id is installed on a complete build", function()
	local EPA = fresh()
	local g = globals()

	T.truthy(EPA.hooks.install(g))
	T.eq(#EPA.hooks.IDS, 5, "five hooks, down from nine -- see runtime/hooks.lua")

	for _, id in ipairs(EPA.hooks.IDS) do
		T.truthy(g.Hooks.installed(id), "hook '" .. id .. "' was declared but not installed")
	end
end)

T.test("no hook id is installed that is not declared", function()
	local EPA = fresh()
	local g = globals()
	EPA.hooks.install(g)

	local declared = {}
	for _, id in ipairs(EPA.hooks.IDS) do declared[id] = true end
	for _, id in ipairs(g.Hooks.ids()) do
		T.truthy(declared[id], "hook '" .. id .. "' was installed but is not in IDS")
	end
end)

T.test("installation is idempotent", function()
	local EPA = fresh()
	local g = globals()

	T.truthy(EPA.hooks.install(g))
	local count = g.Hooks.count()
	T.falsy(EPA.hooks.install(g), "a second install reports it did nothing")
	T.eq(g.Hooks.count(), count, "and installs nothing")
end)

T.test("the original vanilla method still runs after hooking", function()
	local EPA = fresh()
	local g = globals()
	EPA.hooks.install(g)

	local state = setmetatable({
		_calls = {}, _groups = {}, _grenades = {}, _retired = {},
		_task_data = { assault = { active = true, phase = "sustain", target_areas = {} } },
		_t = 10, _ai_enabled = true, _enemy_weapons_hot = true, _whisper_mode = false,
		_drama_data = { amount = 0 }, _criminals = {},
	}, g.GroupAIStateBesiege)

	state:_upd_assault_task()

	T.eq(state._calls[1].name, "_upd_assault_task", "vanilla's own body executed")
end)

T.test("another mod's hook on the same method is unaffected", function()
	local EPA = fresh()
	local g = globals()
	local other_ran = false

	-- A third-party mod that hooked first.
	g.Hooks:PostHook(g.GroupAIStateBesiege, "_upd_assault_task", "OtherMod_Hook",
		function() other_ran = true end)

	EPA.hooks.install(g)

	local state = setmetatable({
		_calls = {}, _groups = {}, _grenades = {}, _retired = {},
		_task_data = { assault = {} }, _t = 0, _drama_data = { amount = 0 },
	}, g.GroupAIStateBesiege)
	state:_upd_assault_task()

	T.truthy(other_ran, "the other mod's hook still fires")
end)

T.test("a missing optional method costs its own hook and nothing else", function()
	local EPA = fresh()
	local g = globals()
	g.GroupAIStateBesiege._begin_assault_task = nil

	T.truthy(EPA.hooks.install(g), "the mod still installs")
	T.falsy(g.Hooks.installed("EPA_BeginAssaultPost"))
	T.truthy(g.Hooks.installed("EPA_AssignGroupsPre"), "the assault cycle is unaffected")
end)

T.test("nothing installs when the decision layer is gone", function()
	local EPA = fresh()
	local g = globals()
	g.GroupAIStateBesiege._set_assault_objective_to_group = nil

	T.falsy(EPA.hooks.install(g))
	T.eq(g.Hooks.count(), 0, "not one hook was installed")
end)

T.test("nothing installs without a hook surface", function()
	local EPA = fresh()
	local g = globals()
	g.Hooks = nil

	T.falsy(EPA.hooks.install(g))
end)

T.test("the master switch does not prevent installation", function()
	local EPA = fresh()
	EPA.config.set("enabled", false)
	local g = globals()

	-- Refusing to install here would make the switch one-way: probe() runs once per
	-- game launch, so re-enabling in the menu could never take effect. The runtime
	-- gate keeps a disabled mod completely inert instead (test_gate, test_dormancy).
	T.truthy(EPA.hooks.install(g), "hooks install so the switch stays reversible")
end)

T.test("installing against junk is a clean no", function()
	local EPA = fresh()
	T.falsy(EPA.hooks.install(nil))
	T.falsy(EPA.hooks.install("not a globals table"))
	T.falsy(EPA.hooks.install({}))
end)

T.test("a hook body that throws is contained", function()
	local EPA = fresh()
	local g = globals()
	EPA.hooks.install(g)
	EPA.controller.cycle = function() error("simulated fault inside the mod") end

	local ok = pcall(g.Hooks.call, "EPA_AssignGroupsPre", {})

	T.truthy(ok, "an error inside a hook body would be a crash inside the director")
end)

T.test("hook bodies do nothing at all while dormant", function()
	local EPA = fresh()
	local g = globals()
	EPA.hooks.install(g)

	local state = mock.besiege_state(g.GroupAIStateBesiege, { phase = "anticipation" })
	-- _calls is the stand-in's own instrumentation, which vanilla's body writes;
	-- everything else is game state, which nothing may write.
	local function game_state()
		local copy = mock.deep_copy(state)
		copy._calls = nil
		return copy
	end
	local before = game_state()

	state:_upd_assault_task()

	T.deep_eq(game_state(), before, "an anticipation tick is untouched by the mod")
end)
