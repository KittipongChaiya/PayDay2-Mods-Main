-- Enhanced Police AI :: I11 -- clean opt-out
--
-- The mod ships aggressive on purpose, which is only a defensible default if the
-- way out is complete. With every subsystem switched off the game must be exactly
-- vanilla -- not "close to", not "mostly". That is what makes the toggles a real
-- answer for a player who wants less rather than a token one.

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

local SUBSYSTEMS = { "coordination", "suppression", "breaching", "regroup", "pacing" }

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs(MODULES) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function battlefield(class)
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
		groups[id] = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = 100 })
		area.police.units["lead_" .. id] = leader
	end

	return mock.besiege_state(class, {
		t = 200, groups = groups, criminals = { crew_a = crew },
		target_areas = { a1 }, use_smoke = true, phase = "sustain",
	})
end

local function game_state(state)
	local copy = mock.deep_copy(state)
	copy._calls = nil
	return copy
end

-- Two director ticks so the mod gets a chance to act on an established contact,
-- which is where most of its levers apply.
local function drive(state)
	state:_upd_assault_task()
	state:_upd_assault_task()
	return game_state(state)
end

T.test("with every subsystem off the game is exactly vanilla", function()
	local EPA = fresh()
	for _, key in ipairs(SUBSYSTEMS) do EPA.config.set(key, false) end

	local hooked = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	EPA.hooks.install(hooked)

	local with_mod = drive(battlefield(hooked.GroupAIStateBesiege))
	local vanilla = drive(battlefield(mock.besiege_class()))

	T.deep_eq(with_mod, vanilla, "a fully disabled mod still changed something")
	T.eq(EPA.tactics_map.edited_count(EPA.session), 0, "and edited no unit")
end)

T.test("with every subsystem on the game is not vanilla", function()
	local EPA = fresh()

	local hooked = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	EPA.hooks.install(hooked)

	local with_mod = drive(battlefield(hooked.GroupAIStateBesiege))
	local vanilla = drive(battlefield(mock.besiege_class()))

	T.deep_neq(with_mod, vanilla,
		"the enabled mod changed nothing, so the opt-out test proves nothing")
end)

T.test("each subsystem can be switched off on its own without breaking the rest", function()
	for _, key in ipairs(SUBSYSTEMS) do
		local EPA = fresh()
		EPA.config.set(key, false)

		local hooked = {
			Hooks = mock.make_hooks(),
			GroupAIStateBesiege = mock.besiege_class(),
			GroupAIStateBase = mock.base_class(),
		}
		EPA.hooks.install(hooked)

		local ok = pcall(drive, battlefield(hooked.GroupAIStateBesiege))

		T.truthy(ok, "disabling '" .. key .. "' broke the cycle")
		T.falsy(EPA.session.is_fused("cycle"), "disabling '" .. key .. "' caused a fault")
		T.falsy(EPA.session.is_fused("plan"), "disabling '" .. key .. "' faulted the planner")
		T.falsy(EPA.session.is_fused("shaping"), "disabling '" .. key .. "' faulted the writer")
	end
end)

T.test("the restrained preset is genuinely calmer than the default", function()
	local EPA = fresh()

	EPA.config.apply_preset("restrained")
	local patient = EPA.pacing.required_dwell(EPA.config, EPA.session)
	EPA.config.apply_preset("tactical")
	local standard = EPA.pacing.required_dwell(EPA.config, EPA.session)
	EPA.config.apply_preset("relentless")

	T.lt(standard, patient, "restrained squads wait longer before committing")
	T.lt(EPA.pacing.required_dwell(EPA.config, EPA.session), standard,
		"and relentless squads wait less than the default")
end)
