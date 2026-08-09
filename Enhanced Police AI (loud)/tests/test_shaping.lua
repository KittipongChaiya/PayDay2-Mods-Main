-- Enhanced Police AI :: the write side
--
-- shaping is the only module that writes to the live game, and everything it is
-- allowed to write is on one whitelist. These tests hold it to that list, hold
-- every value it writes inside its field's domain (I4), and -- most importantly --
-- prove the point of the whole design: shaping an input changes the decision
-- vanilla itself then makes.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "core/session.lua",
		"tactics/threat.lua", "tactics/roles.lua", "tactics/regroup.lua",
		"tactics/coordination.lua", "tactics/pacing.lua", "tactics/suppression.lua",
		"tactics/plan.lua", "runtime/tactics_map.lua", "runtime/shaping.lua",
	}) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

-- A live battlefield: rooms 1 and 2 approach room 3, where the crew is.
local function live(opts)
	opts = opts or {}
	local a1 = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local a2 = mock.area(2, { pos = mock.pos(500, 0, 0) })
	local a3 = mock.area(3, { pos = mock.pos(900, 0, 0) })
	a1.neighbours[3] = a3 ; a3.neighbours[1] = a1
	a2.neighbours[3] = a3 ; a3.neighbours[2] = a2

	local crew = mock.criminal("crew_a", { pos = mock.pos(900, 0, 0), nav_seg = 3 })
	a3.criminal.units.crew_a = crew

	local function squad(id, tactics, area, in_place_t)
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		local g = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = in_place_t })
		area.police.units["lead_" .. id] = leader
		return g
	end

	-- Squad 2 carries ranged_fire as well as charge, which is the interesting
	-- case: vanilla holds a ranged squad for a further fifteen seconds at
	-- groupaistatebesiege.lua:3116 even once it is in contact.
	local groups = {
		[1] = squad(1, { "ranged_fire", "provide_coverfire", "flank" }, a1, opts.in_place_t or 190),
		[2] = squad(2, { "ranged_fire", "charge", "provide_coverfire", "flash_grenade" }, a1, opts.in_place_t or 190),
		[3] = squad(3, { "flank", "charge", "smoke_grenade" }, a2, opts.in_place_t or 190),
	}

	local state = mock.besiege_state(mock.besiege_class(), {
		t = 200,
		groups = groups,
		criminals = { crew_a = crew },
		target_areas = { opts.director_target_area or a1 },
		use_smoke = true,
	})
	return state, { a1 = a1, a2 = a2, a3 = a3 }
end

local function plan_and_apply(EPA, state)
	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)
	return plan, EPA.shaping.apply(plan, state, EPA.session)
end

-- shaping needs the snapshot module too.
local function fresh_full()
	local EPA = fresh()
	mock.load("runtime/snapshot.lua")
	return EPA
end

T.test("shaping writes only whitelisted fields", function()
	local EPA = fresh_full()
	local state = live()

	local _, report = plan_and_apply(EPA, state)

	T.truthy(report.writes > 0, "the plan produced writes")
	for field in pairs(report.fields) do
		T.truthy(EPA.shaping.WRITABLE[field], "'" .. field .. "' is not on the write whitelist")
	end
end)

T.test("shaping an input changes the decision vanilla then makes", function()
	local EPA = fresh_full()

	-- Cycle 1 is where vanilla establishes contact (its open_fire branch); cycle 2
	-- is where the units report in place and vanilla stamps in_place_t (:2719).
	-- Only after that has a squad a dwell for anything to act on.
	local function settle(state)
		state:_assign_enemy_groups_to_assault("sustain")
		state:_assign_enemy_groups_to_assault("sustain")
		state._t = state._t + 12   -- long enough for the mod, short of vanilla's 15
	end

	local baseline = live()
	settle(baseline)
	baseline:_assign_enemy_groups_to_assault("sustain")
	local vanilla_decision = baseline._groups[2]._decision

	local state = live()
	settle(state)
	plan_and_apply(EPA, state)
	state:_assign_enemy_groups_to_assault("sustain")

	T.neq(vanilla_decision, "push",
		"twelve seconds is under vanilla's own `> 15`, so it holds the squad")
	T.eq(state._groups[2]._decision, "push",
		"the committed assault element moves now instead")
end)

T.test("the fixing element is not pushed forward", function()
	local EPA = fresh_full()
	local state = live()
	state:_assign_enemy_groups_to_assault("sustain")
	state:_assign_enemy_groups_to_assault("sustain")
	state._t = state._t + 12

	local plan = plan_and_apply(EPA, state)
	state:_assign_enemy_groups_to_assault("sustain")

	T.eq(plan.groups[1].job, EPA.coordination.JOB.FIX)
	T.neq(state._groups[1]._decision, "push",
		"the squad holding contact is left on vanilla's own timer")
end)

T.test("in-place times written are inside their domain", function()
	local EPA = fresh_full()
	local state = live()

	plan_and_apply(EPA, state)

	for _, group in pairs(state._groups) do
		local v = group.in_place_t
		if v ~= nil then
			T.eq(type(v), "number", "an in-place time is a number")
			T.lte(v, state._t, "and never in the future")
			T.lte(state._t - EPA.pacing.MAX_BACKDATE, v, "and never further back than the domain allows")
		end
	end
end)

T.test("the grenade window is opened with vanilla's own floor as the re-arm", function()
	local EPA = fresh_full()
	local state = live()

	local plan = plan_and_apply(EPA, state)

	T.truthy(plan.suppression.open)
	T.truthy(state._task_data.assault.use_smoke, "the window is open for this entry")
	T.eq(state._task_data.assault.use_smoke_timer, plan.suppression.earliest_next)
	T.eq(EPA.session.grenade_window_t, state._t, "and the window is recorded so the floor is enforced")
end)


T.test("a withdrawal goes through vanilla's own retire path", function()
	local EPA = fresh_full()
	local state = live()
	EPA.session.note_strength(3, 8)
	EPA.session.note_strength(3, 1)

	local plan = plan_and_apply(EPA, state)

	T.eq(plan.groups[3].job, EPA.coordination.JOB.WITHDRAW)
	T.contains(state._retired, 3, "vanilla's _assign_group_to_retire did the work")
end)

T.test("a squad that died between analysis and application is skipped, not chased", function()
	local EPA = fresh_full()
	local state = live()
	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)

	state._groups[2] = nil   -- wiped out while the plan was being made

	local report = EPA.shaping.apply(plan, state, EPA.session)

	T.truthy(report, "application completed")
	T.truthy(report.skipped >= 1, "the missing squad was skipped")
end)

T.test("an empty plan writes nothing at all", function()
	local EPA = fresh_full()
	local state = live()
	local before = mock.deep_copy(state)

	local report = EPA.shaping.apply(EPA.plan.build({}, EPA.session, EPA.config), state, EPA.session)

	T.eq(report.writes, 0)
	T.deep_eq(state, before, "an empty plan is a no-op on the live state")
end)

T.test("applying a malformed plan is a no-op, not a crash", function()
	local EPA = fresh_full()
	local state = live()

	T.eq(EPA.shaping.apply(nil, state, EPA.session).writes, 0)
	T.eq(EPA.shaping.apply({ groups = {}, group_order = {} }, nil, EPA.session).writes, 0)
end)

T.test("shaping never writes to tweak_data", function()
	local EPA = fresh_full()
	local state = live()
	local before = mock.deep_copy(_G.tweak_data)

	plan_and_apply(EPA, state)

	T.deep_eq(_G.tweak_data, before, "the game's balance numbers are untouched")
end)

T.test("applying the same plan twice is idempotent", function()
	local EPA = fresh_full()
	local state = live()
	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)

	EPA.shaping.apply(plan, state, EPA.session)
	local after_first = mock.deep_copy(state)
	EPA.shaping.apply(plan, state, EPA.session)

	T.deep_eq(state, after_first, "re-applying an unchanged plan changes nothing further")
end)

--============================================================================
-- Levers verified against the real vanilla branch structure
--============================================================================
-- These exist because the first version of this suite certified a flanking
-- feature that could never fire: push and flank are mutually exclusive in vanilla
-- (groupaistatebesiege.lua:3171), and the mod was setting push on exactly the
-- squads it wanted to flank.

T.test("denying ranged_fire on a flank-capable squad destroys its flank", function()
	local EPA = fresh_full()

	-- Squad 1 fixes on the direct approach; squad 3 is flank-capable and further
	-- out, so vanilla would run its alternate-approach search.
	local state = live()
	state._groups[3].units.lead_3.tactics = { "ranged_fire", "provide_coverfire", "flank" }
	state._groups[3].units.lead_3.tactics_map =
		{ ranged_fire = true, provide_coverfire = true, flank = true }

	-- Hand-apply the denial the old design made, and confirm it costs the flank.
	EPA.tactics_map.deny(state._groups[3].units.lead_3, { "ranged_fire" }, EPA.session)
	state:_assign_enemy_groups_to_assault("sustain")
	state:_assign_enemy_groups_to_assault("sustain")

	T.falsy(state._groups[3]._used_flank,
		"vanilla gates the flank search on `not push`; denying ranged_fire sets push")
end)

T.test("the mod never denies ranged_fire, so a flank-capable squad keeps its flank", function()
	local EPA = fresh_full()
	local state = live()

	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)

	for id, d in pairs(plan.groups) do
		if d.deny_tactics then
			for _, name in ipairs(d.deny_tactics) do
				T.neq(name, "ranged_fire",
					"squad " .. id .. ": denying ranged_fire sets vanilla's push flag")
				T.neq(name, "flank",
					"squad " .. id .. ": the mod must never remove a flank it cannot restore")
			end
		end
	end
end)

T.test("a back-dated squad satisfies vanilla's own fifteen-second push threshold", function()
	local EPA = fresh_full()
	local state = live()

	-- Establish contact, let the units arrive, then let the squad dwell.
	state:_assign_enemy_groups_to_assault("sustain")
	state:_assign_enemy_groups_to_assault("sustain")
	state._t = state._t + 12

	local before = state._groups[2].in_place_t
	plan_and_apply(EPA, state)
	local after = state._groups[2].in_place_t

	T.lte(after, before, "in_place_t only ever moves backwards, never forwards")
	T.lt(15, state._t - after,
		"the written value satisfies groupaistatebesiege.lua:3116's `> 15`")
end)

T.test("the assault's target areas are never written", function()
	local EPA = fresh_full()
	local state, world = live()
	local before = state._task_data.assault.target_areas[1]

	state:_assign_enemy_groups_to_assault("sustain")
	plan_and_apply(EPA, state)

	-- groupaistatebesiege.lua:666 feeds target_areas[1] to
	-- _find_spawn_group_near_area, so writing it would move where reinforcements
	-- spawn -- which this mod promises not to do.
	T.eq(state._task_data.assault.target_areas[1], before,
		"repointing the assault also repoints spawn selection")
	T.falsy(EPA.shaping.WRITABLE.target_areas, "and it is off the write whitelist")
end)

T.test("tactic denials do not accumulate across cycles", function()
	local EPA = fresh_full()
	local state = live()
	-- A shield squad that can also charge: the one case the mod still denies.
	state._groups[3].units.lead_3.tactics = { "shield", "charge", "provide_support" }
	state._groups[3].units.lead_3.tactics_map =
		{ shield = true, charge = true, provide_support = true }

	for _ = 1, 20 do
		state._t = state._t + 2
		state:_assign_enemy_groups_to_assault("sustain")
		plan_and_apply(EPA, state)
	end

	local tactics = state._groups[3].units.lead_3.tactics
	T.truthy(EPA.util.index_of(tactics, "shield"), "the squad still has its shield")
	T.truthy(EPA.util.index_of(tactics, "provide_support"), "and its support")
	T.lte(2, #tactics, "twenty cycles did not strip the squad to nothing")
end)
