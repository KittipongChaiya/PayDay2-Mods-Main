-- Enhanced Police AI :: squad coordination
--
-- This is the mod's central claim: squads are given complementary jobs instead of
-- each deciding alone. The tests pin the rules that make a job allocation
-- *coordinated* -- a mover is always supported, axes are distinct, and nobody is
-- given a job their tactics cannot carry out.
--
-- They also pin what the mod deliberately does NOT do: there is no global cap that
-- suppresses an otherwise-valid manoeuvre. Coordination shapes timing and
-- direction, never willingness.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
	mock.load("core/session.lua")
	mock.load("tactics/threat.lua")
	mock.load("tactics/roles.lua")
	mock.load("tactics/regroup.lua")
	mock.load("tactics/coordination.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local TACTICS = {
	rifle = { "ranged_fire", "provide_coverfire", "provide_support" },
	rifle_flank = { "ranged_fire", "provide_coverfire", "flank", "flash_grenade" },
	shotgun = { "charge", "provide_coverfire", "deathguard", "flash_grenade" },
	tazer = { "flank", "charge", "provide_coverfire", "smoke_grenade", "murder" },
	shield = { "shield", "ranged_fire", "provide_support", "murder", "deathguard" },
	tank = { "charge", "provide_coverfire", "murder" },
}

-- Target room (3) holds the crew. Rooms 1 and 2 are separate approaches to it.
local function world(groups_spec, opts)
	opts = opts or {}
	local snap = {
		t = opts.t or 100,
		phase = "sustain",
		areas = {
			[1] = { id = 1, pos = { x = 0, y = 0, z = 0 }, criminal_count = 0, police_count = 0, neighbours = { 3 } },
			[2] = { id = 2, pos = { x = 500, y = 0, z = 0 }, criminal_count = 0, police_count = 0, neighbours = { 3 } },
			[3] = { id = 3, pos = { x = 900, y = 0, z = 0 }, criminal_count = 1, police_count = 0, neighbours = { 1, 2 }, has_criminals = true },
		},
		criminals = {
			crew_a = { key = "crew_a", active = true, area_id = 3, pos = { x = 900, y = 0, z = 0 } },
		},
		criminal_order = { "crew_a" },
		active_criminal_count = 1,
		target_area_id = 3,
		groups = {},
		group_order = {},
		grenades = { available = true, timer = 0, min_interval = 25 },
	}
	if opts.no_crew then
		snap.criminals, snap.criminal_order, snap.active_criminal_count = {}, {}, 0
		snap.areas[3].criminal_count, snap.areas[3].has_criminals = 0, nil
	end

	for _, spec in ipairs(groups_spec) do
		local tactics = TACTICS[spec.kind]
		local map = {}
		for _, name in ipairs(tactics) do map[name] = true end
		snap.groups[spec.id] = {
			id = spec.id,
			unit_count = spec.unit_count or 4,
			tactics = tactics,
			tactics_map = map,
			area_id = spec.area_id or 1,
			in_place_t = spec.in_place_t or 90,
			is_chasing = spec.is_chasing,
			pos = { x = 0, y = 0, z = 0 },
			objective = spec.objective or { type = "assault_area" },
		}
		snap.group_order[#snap.group_order + 1] = spec.id
	end
	table.sort(snap.group_order)
	return snap
end

local function plan_for(EPA, snap)
	return EPA.coordination.allocate(snap, EPA.session, EPA.config)
end

T.test("a lone squad facing the crew is told to fix them, not to charge alone", function()
	local EPA = fresh()
	local snap = world({ { id = 1, kind = "rifle" } })

	local jobs = plan_for(EPA, snap)

	T.eq(jobs[1].job, EPA.coordination.JOB.FIX,
		"with nobody to support it, a single squad holds contact")
end)

T.test("an assault element only moves while another squad fixes the crew", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shotgun" },
	})

	local jobs = plan_for(EPA, snap)

	T.eq(jobs[1].job, EPA.coordination.JOB.FIX, "the rifle squad fixes")
	T.eq(jobs[2].job, EPA.coordination.JOB.ASSAULT, "and the shotgun squad moves")
end)

T.test("no squad is sent to move when none can hold the crew in contact", function()
	local EPA = fresh()
	-- Two assault squads and nobody able to fix: one must take the fixing job.
	local snap = world({
		{ id = 1, kind = "shotgun" },
		{ id = 2, kind = "shotgun" },
	})

	local jobs = plan_for(EPA, snap)

	local fixers = 0
	for _, j in pairs(jobs) do
		if j.job == EPA.coordination.JOB.FIX then fixers = fixers + 1 end
	end
	T.truthy(fixers >= 1, "somebody always holds contact before anybody moves")
end)




T.test("a squad is never given a job its tactics cannot carry out", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shield" },
		{ id = 3, kind = "rifle" },
	})

	local jobs = plan_for(EPA, snap)

	for id, job in pairs(jobs) do
		local caps = EPA.roles.classify(snap.groups[id])
		if job.job == EPA.coordination.JOB.BREACH
			or job.job == EPA.coordination.JOB.ASSAULT then
			T.truthy(caps.can_charge, "squad " .. id .. " was told to close without the tactic")
		end
	end
end)

T.test("a shield wall is given the anchor job rather than a moving one", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shield" },
		{ id = 3, kind = "shotgun" },
	})

	local jobs = plan_for(EPA, snap)

	T.eq(jobs[2].job, EPA.coordination.JOB.HOLD, "shields hold ground, they do not manoeuvre")
end)

T.test("a stalled attack designates a breacher instead of grinding", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle", in_place_t = 10 },   -- in place for 90 seconds
		{ id = 2, kind = "tank", in_place_t = 10 },
	})

	local jobs = plan_for(EPA, snap)

	T.eq(jobs[2].job, EPA.coordination.JOB.BREACH,
		"the heavy squad forces the entry once the attack has stalled")
	T.eq(jobs[2].target_area_id, 3, "at the room that is holding them up")
end)

T.test("a spent squad is told to withdraw and is not counted on for a job", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shotgun", unit_count = 1 },
		{ id = 3, kind = "shotgun" },
	})
	EPA.session.note_strength(2, 6)
	EPA.session.note_strength(2, 1)

	local jobs = plan_for(EPA, snap)

	T.eq(jobs[2].job, EPA.coordination.JOB.WITHDRAW, "a squad shot to pieces pulls out")
end)

T.test("with no crew to attack nothing is coordinated", function()
	local EPA = fresh()
	local snap = world({ { id = 1, kind = "rifle" }, { id = 2, kind = "shotgun" } }, { no_crew = true })

	local jobs = plan_for(EPA, snap)

	for id, job in pairs(jobs) do
		T.eq(job.job, EPA.coordination.JOB.NONE,
			"squad " .. id .. " is left to vanilla when there is nothing to coordinate against")
	end
end)

T.test("allocation is deterministic and does not mutate the snapshot", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shotgun" },
		{ id = 3, kind = "tazer", area_id = 2 },
	})
	local before = mock.deep_copy(snap)

	local first = plan_for(EPA, snap)
	local second = plan_for(EPA, snap)

	T.deep_eq(snap, before, "the coordinator does not write to the snapshot")
	T.deep_eq(first, second, "the same battlefield produces the same allocation")
end)

T.test("every squad in the snapshot receives an allocation", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shotgun" },
		{ id = 3, kind = "shield" },
		{ id = 4, kind = "tazer", area_id = 2 },
	})

	local jobs = plan_for(EPA, snap)

	for _, id in ipairs(snap.group_order) do
		T.truthy(jobs[id], "squad " .. id .. " has an allocation")
		T.truthy(EPA.coordination.JOB_NAMES[jobs[id].job], "and it is a declared job")
		T.truthy(jobs[id].reason, "with a reason, for the debug log")
	end
end)

T.test("more squads than jobs does not leave capable squads idle", function()
	local EPA = fresh()
	local spec = {}
	for id = 1, 8 do
		spec[#spec + 1] = { id = id, kind = id % 2 == 0 and "shotgun" or "rifle" }
	end

	local jobs = plan_for(EPA, world(spec))

	local moving = 0
	for _, j in pairs(jobs) do
		if j.job == EPA.coordination.JOB.ASSAULT or j.job == EPA.coordination.JOB.BREACH then
			moving = moving + 1
		end
	end
	T.lt(1, moving, "a large force presses on more than one squad -- there is no global mover cap")
end)

T.test("flanking is never handed out as a job", function()
	local EPA = fresh()
	local jobs = plan_for(EPA, world({
		{ id = 1, kind = "rifle" },
		{ id = 2, kind = "shotgun" },
		{ id = 3, kind = "tazer", area_id = 2 },
		{ id = 4, kind = "rifle_flank", area_id = 2 },
	}))

	-- Vanilla's flank search (groupaistatebesiege.lua:3171) runs only for a squad
	-- taking the approach branch and is gated on `not push`, so any squad the mod
	-- commits has by construction given up its flank. The mod does not pretend to
	-- order one; it arranges the precondition and otherwise stays out of the way.
	T.eq(EPA.coordination.JOB.FLANK, nil, "there is no FLANK job to hand out")
	for id, j in pairs(jobs) do
		T.truthy(EPA.coordination.JOB_NAMES[j.job], "squad " .. id .. " has a declared job")
	end
end)
