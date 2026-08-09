-- Enhanced Police AI :: I8 -- restoration
--
-- Whatever the mod writes must either be put back when it goes dormant, or be a
-- field vanilla recomputes on its own next cycle. Nothing may outlive the assault
-- it was written for -- otherwise a heist that goes quiet leaves squads carrying
-- edits nobody will ever undo.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "core/session.lua",
		"tactics/threat.lua", "tactics/roles.lua", "tactics/regroup.lua",
		"tactics/coordination.lua", "tactics/pacing.lua", "tactics/suppression.lua",
		"tactics/plan.lua", "runtime/snapshot.lua", "runtime/tactics_map.lua",
		"runtime/shaping.lua",
	}) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function live()
	local a1 = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local a3 = mock.area(3, { pos = mock.pos(900, 0, 0) })
	a1.neighbours[3] = a3 ; a3.neighbours[1] = a1

	local crew = mock.criminal("crew_a", { pos = mock.pos(900, 0, 0), nav_seg = 3, area = a3 })
	a3.criminal.units.crew_a = crew

	-- shield + charge is the one combination the mod still narrows: an anchoring
	-- squad that would otherwise convert to a rush (groupaistatebesiege.lua:3073).
	local shared_tactics = { "shield", "charge", "provide_support" }
	local shared_map = { shield = true, charge = true, provide_support = true }
	local groups = {}
	for id = 1, 2 do
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = shared_tactics, tactics_map = shared_map })
		groups[id] = mock.group(id, { area = a1, units = { ["lead_" .. id] = leader }, in_place_t = 190 })
		a1.police.units["lead_" .. id] = leader
	end

	local state = mock.besiege_state(mock.besiege_class(), {
		t = 200, groups = groups, criminals = { crew_a = crew },
		target_areas = { a3 }, use_smoke = true,
	})
	return state, shared_tactics, shared_map
end

local function run_cycle(EPA, state)
	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)
	return EPA.shaping.apply(plan, state, EPA.session)
end

T.test("restoring puts every edited unit back exactly as vanilla had it", function()
	local EPA = fresh()
	local state, shared_tactics, shared_map = live()

	run_cycle(EPA, state)
	local edited = EPA.tactics_map.edited_count(EPA.session)
	T.truthy(edited > 0, "the cycle edited at least one unit")

	EPA.shaping.restore(EPA.session)

	for _, group in pairs(state._groups) do
		for _, u_data in pairs(group.units) do
			T.eq(u_data.tactics, shared_tactics, "the unit points at the shared array again")
			T.eq(u_data.tactics_map, shared_map, "and at the shared map")
		end
	end
end)

T.test("the shared tweak arrays are byte-identical after a cycle and a restore", function()
	local EPA = fresh()
	local state, shared_tactics = live()
	local before = mock.deep_copy(shared_tactics)

	run_cycle(EPA, state)
	EPA.shaping.restore(EPA.session)

	T.deep_eq(shared_tactics, before)
end)

T.test("restoring twice is safe", function()
	local EPA = fresh()
	local state = live()
	run_cycle(EPA, state)

	EPA.shaping.restore(EPA.session)
	T.eq(EPA.shaping.restore(EPA.session), 0, "the second restore has nothing left to do")
	T.eq(EPA.tactics_map.edited_count(EPA.session), 0)
end)

T.test("a heist ending clears the edit registry", function()
	local EPA = fresh()
	local state = live()
	run_cycle(EPA, state)

	EPA.shaping.restore(EPA.session)
	EPA.session.reset_session()

	T.eq(EPA.tactics_map.edited_count(EPA.session), 0)
end)

T.test("the fields left unrestored are ones vanilla recomputes itself", function()
	local EPA = fresh()
	local state = live()
	local report = run_cycle(EPA, state)

	-- Everything written that is not restorable must be a field vanilla owns and
	-- rewrites on its own cycle: the squad dwell timer, the grenade window and the
	-- assault's target area. That is the whole justification for writing them.
	local SELF_HEALING = { in_place_t = true, use_smoke = true, use_smoke_timer = true }
	local RESTORABLE = { tactics = true, tactics_map = true }

	for field in pairs(report.fields) do
		T.truthy(SELF_HEALING[field] or RESTORABLE[field],
			"'" .. field .. "' is neither restorable nor recomputed by vanilla")
	end
end)

T.test("restoring with no session state is a no-op, not a crash", function()
	local EPA = fresh()
	T.eq(EPA.shaping.restore({}), 0)
	T.eq(EPA.shaping.restore(nil), 0)
end)
