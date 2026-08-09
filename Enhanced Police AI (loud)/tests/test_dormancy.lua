-- Enhanced Police AI :: I1 -- dormancy
--
-- The mod's central promise, asserted the only way it can honestly be asserted:
-- install the real hooks, drive a real director tick, and compare the entire game
-- state tree before and afterwards. Not "the mod returned early" -- "the game is
-- byte-for-byte where it was".
--
-- Every dormant condition gets its own run, so a condition that quietly stops
-- being enforced fails here rather than widening the mod's reach unnoticed.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local MODULES = {
	"log.lua", "core/util.lua", "config.lua", "core/capabilities.lua",
	"core/budget.lua", "core/session.lua", "tactics/threat.lua", "tactics/roles.lua",
	"tactics/regroup.lua", "tactics/coordination.lua", "tactics/pacing.lua",
	"tactics/suppression.lua", "tactics/plan.lua", "runtime/snapshot.lua",
	"runtime/tactics_map.lua", "runtime/shaping.lua", "runtime/controller.lua",
	"runtime/hooks.lua",
}

local function fresh(engine_opts)
	mock.fresh_epa()
	mock.install_engine(engine_opts)
	for _, m in ipairs(MODULES) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

-- A live battlefield with everything the mod would want to touch: squads settled
-- long enough to commit, crew to attack, and grenades available.
local function battlefield(class, opts)
	opts = opts or {}
	local a1 = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local a2 = mock.area(2, { pos = mock.pos(500, 0, 0) })
	local a3 = mock.area(3, { pos = mock.pos(900, 0, 0) })
	a1.neighbours[3] = a3 ; a3.neighbours[1] = a1
	a2.neighbours[3] = a3 ; a3.neighbours[2] = a2

	local crew = mock.criminal("crew_a", { pos = mock.pos(900, 0, 0), nav_seg = 3, area = a3 })
	a3.criminal.units.crew_a = crew

	local KINDS = {
		{ "ranged_fire", "provide_coverfire", "flank" },
		{ "ranged_fire", "charge", "provide_coverfire", "flash_grenade" },
		{ "shield", "charge", "provide_support" },
	}
	local groups = {}
	for id = 1, 3 do
		local tactics = KINDS[id]
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local area = id == 3 and a2 or a1
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		groups[id] = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = 190 })
		area.police.units["lead_" .. id] = leader
	end

	opts.t = 200
	opts.groups = groups
	opts.criminals = { crew_a = crew }
	opts.target_areas = { a1 }
	opts.use_smoke = true
	return mock.besiege_state(class, opts)
end

-- The whole game state minus the stand-in's own call log, which is instrumentation
-- rather than game state.
local function game_state(state)
	local copy = mock.deep_copy(state)
	copy._calls = nil
	return copy
end

-- Drive one director tick on an identical battlefield with the mod installed and
-- without it, and return both resulting states.
--
-- The comparison is deliberately against vanilla-alone rather than against the
-- starting state: vanilla changes plenty by itself on any tick, and the invariant
-- that matters is not "nothing happened" but "nothing happened that vanilla would
-- not have done anyway".
local function run_both(engine_opts, state_opts, mutate_config)
	local EPA = fresh(engine_opts)
	if mutate_config then mutate_config(EPA) end

	local hooked = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	local installed = EPA.hooks.install(hooked)

	local with_mod = battlefield(hooked.GroupAIStateBesiege, state_opts)
	local tweak_before = mock.deep_copy(_G.tweak_data)
	with_mod:_upd_assault_task()

	local vanilla = battlefield(mock.besiege_class(), state_opts)
	vanilla:_upd_assault_task()

	return EPA, game_state(with_mod), game_state(vanilla), tweak_before, hooked, installed
end

local function assert_dormant(label, engine_opts, state_opts)
	local EPA, with_mod, vanilla, tweak_before = run_both(engine_opts, state_opts)

	T.deep_eq(with_mod, vanilla, label .. ": the mod changed what vanilla would have done")
	T.deep_eq(_G.tweak_data, tweak_before, label .. ": tweak data was modified")
	T.eq(EPA.tactics_map.edited_count(EPA.session), 0, label .. ": a unit was edited")
	T.falsy(EPA.session.active, label .. ": the mod considered itself active")
end

T.test("dormant during anticipation", function()
	assert_dormant("anticipation", nil, { phase = "anticipation" })
end)

T.test("dormant during fade", function()
	assert_dormant("fade", nil, { phase = "fade" })
end)

T.test("dormant with no assault task active -- control and regroup", function()
	assert_dormant("no assault", nil, { assault_active = false, phase = "sustain" })
end)

T.test("dormant in stealth", function()
	assert_dormant("stealth", nil, { whisper_mode = true })
end)

T.test("dormant before the heist goes loud", function()
	assert_dormant("not loud", nil, { weapons_hot = false })
end)

T.test("dormant with the AI disabled", function()
	assert_dormant("ai disabled", nil, { ai_enabled = false })
end)

T.test("dormant on a client", function()
	assert_dormant("client", { is_server = false }, {})
end)

T.test("dormant when the mod is switched off", function()
	local _, with_mod, vanilla, _, hooked = run_both(nil, { phase = "sustain" },
		function(EPA) EPA.config.set("enabled", false) end)

	T.deep_eq(with_mod, vanilla, "switched off: the mod changed something")
	-- The hooks DO install: consulting the master switch at install time made it a
	-- one-way switch (see core/capabilities.lua). The runtime gate is what keeps a
	-- disabled mod inert, and this assertion is that it does.
	T.truthy(hooked.Hooks.count() > 0, "the hooks are installed but do nothing")
end)

-- The control case. If an active assault does not differ from vanilla, every test
-- above is vacuous.
T.test("and NOT dormant during an assault being pressed", function()
	local EPA, with_mod, vanilla = run_both(nil, { phase = "sustain" })

	T.deep_neq(with_mod, vanilla,
		"the mod did nothing during an active assault, so the dormancy tests prove nothing")
	T.truthy(EPA.session.active)
end)

T.test("an assault that ends restores every unit the mod edited", function()
	local EPA = fresh()
	local g = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	EPA.hooks.install(g)

	local state = battlefield(g.GroupAIStateBesiege, { phase = "sustain" })
	state:_upd_assault_task()
	T.truthy(EPA.tactics_map.edited_count(EPA.session) > 0, "the assault edited units")

	state._task_data.assault.phase = "fade"
	state:_upd_assault_task()

	T.eq(EPA.tactics_map.edited_count(EPA.session), 0,
		"the assault ending put every unit back")
	T.falsy(EPA.session.active)
end)
