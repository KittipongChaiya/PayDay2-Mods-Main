-- Enhanced Police AI :: plan composition
--
-- The plan is the whole decision, expressed as directives the writer can apply and
-- nothing else. Its contract is narrow on purpose: it may only ever ask for
-- tactics to be REMOVED from a squad, never added. Removing one picks between
-- options vanilla already had for that unit; adding one would be inventing
-- behaviour the game never gave it.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "core/session.lua",
		"tactics/threat.lua", "tactics/roles.lua", "tactics/regroup.lua",
		"tactics/coordination.lua", "tactics/pacing.lua", "tactics/suppression.lua",
		"tactics/plan.lua",
	}) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local TACTICS = {
	rifle = { "ranged_fire", "provide_coverfire", "provide_support" },
	rifle_flank = { "ranged_fire", "provide_coverfire", "flank", "flash_grenade" },
	shotgun = { "charge", "provide_coverfire", "deathguard", "flash_grenade" },
	tazer = { "flank", "charge", "provide_coverfire", "smoke_grenade", "murder" },
}

local function world(spec, opts)
	opts = opts or {}
	local snap = {
		t = opts.t or 200,
		phase = "sustain",
		assault_number = 1,
		areas = {
			[1] = { id = 1, criminal_count = 0, police_count = 2, neighbours = { 3 }, pos = { x = 0, y = 0, z = 0 } },
			[2] = { id = 2, criminal_count = 0, police_count = 0, neighbours = { 3 }, pos = { x = 500, y = 0, z = 0 } },
			[3] = { id = 3, criminal_count = 1, police_count = 0, neighbours = { 1, 2 }, has_criminals = true, pos = { x = 900, y = 0, z = 0 } },
		},
		criminals = { crew_a = { key = "crew_a", active = true, area_id = 3, pos = { x = 900, y = 0, z = 0 } } },
		criminal_order = { "crew_a" },
		active_criminal_count = 1,
		target_area_id = opts.director_target or 3,
		groups = {}, group_order = {},
		grenades = { available = true, timer = 0, min_interval = 25 },
	}
	for _, s in ipairs(spec) do
		local tactics = TACTICS[s.kind]
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		snap.groups[s.id] = {
			id = s.id, unit_count = 4, tactics = tactics, tactics_map = map,
			-- Settled long enough to commit, but not long enough to count as a
			-- stalled attack -- that case has its own test in test_coordination.
			area_id = s.area_id or 1, in_place_t = s.in_place_t or 190,
			pos = { x = 0, y = 0, z = 0 }, objective = { type = "assault_area" },
		}
		snap.group_order[#snap.group_order + 1] = s.id
	end
	table.sort(snap.group_order)
	return snap
end

local STANDARD = { { id = 1, kind = "rifle" }, { id = 2, kind = "shotgun" }, { id = 3, kind = "tazer", area_id = 2 } }

T.test("the plan covers every squad and carries the cycle context", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world(STANDARD), EPA.session, EPA.config)

	T.eq(plan.t, 200)
	T.eq(plan.phase, "sustain")
	T.deep_eq(plan.group_order, { 1, 2, 3 })
	for _, id in ipairs(plan.group_order) do
		T.truthy(plan.groups[id], "squad " .. id .. " has a directive")
		T.truthy(plan.groups[id].job)
	end
end)

T.test("the plan never asks for a tactic to be added", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world(STANDARD), EPA.session, EPA.config)

	for id, d in pairs(plan.groups) do
		T.eq(d.grant_tactics, nil, "squad " .. id .. " was granted a tactic it may not have")
		if d.deny_tactics then
			local snap_map = world(STANDARD).groups[id].tactics_map
			for _, name in ipairs(d.deny_tactics) do
				T.truthy(snap_map[name],
					"squad " .. id .. " was told to drop '" .. name .. "', which it never had")
				T.neq(name, "ranged_fire",
					"denying ranged_fire sets vanilla's push flag and destroys the flank")
				T.neq(name, "flank", "the mod never removes a flank")
			end
		end
	end
end)


T.test("a committing assault element is given a dwell vanilla will act on", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world(STANDARD), EPA.session, EPA.config)
	local lead = plan.groups[2]

	T.eq(lead.job, EPA.coordination.JOB.ASSAULT)
	T.truthy(lead.commit, "it has been in place long enough to move")
	T.eq(type(lead.in_place_t), "number", "and is given the in-place time that lets vanilla push it")
	T.lte(lead.in_place_t, 200, "which is never in the future")
	T.lt(EPA.pacing.VANILLA_PUSH_DWELL, 200 - lead.in_place_t,
		"and which clears vanilla's own `> 15` at groupaistatebesiege.lua:3116")
end)

T.test("a squad that has only just arrived is not committed", function()
	local EPA = fresh()
	local snap = world({ { id = 1, kind = "rifle" }, { id = 2, kind = "shotgun", in_place_t = 199 } })
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)

	T.falsy(plan.groups[2].commit, "one second in place is not a settled squad")
	T.eq(plan.groups[2].in_place_t, nil, "and nothing is written to its timer")
end)




T.test("the plan opens the grenade window for a committing entry", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world(STANDARD), EPA.session, EPA.config)

	T.truthy(plan.suppression.open, "the shotgun squad carries flashbangs and is going in")
end)

T.test("a spent squad's directive is to withdraw and nothing else", function()
	local EPA = fresh()
	local snap = world({
		{ id = 1, kind = "rifle" }, { id = 2, kind = "shotgun" },
		{ id = 3, kind = "tazer", area_id = 2 }, { id = 4, kind = "shotgun" },
	})
	EPA.session.note_strength(4, 8)
	EPA.session.note_strength(4, 1)

	local d = EPA.plan.build(snap, EPA.session, EPA.config).groups[4]

	T.eq(d.job, EPA.coordination.JOB.WITHDRAW)
	T.truthy(d.withdraw)
	T.falsy(d.commit, "a squad that is leaving is not also being sent forward")
end)

T.test("an empty battlefield produces a plan with no directives", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world({}), EPA.session, EPA.config)

	T.deep_eq(plan.group_order, {})
	T.eq(next(plan.groups), nil)
	T.falsy(plan.suppression.open)
end)

T.test("building a plan does not mutate the snapshot", function()
	local EPA = fresh()
	local snap = world(STANDARD)
	local before = mock.deep_copy(snap)

	EPA.plan.build(snap, EPA.session, EPA.config)

	T.deep_eq(snap, before)
end)

T.test("a malformed snapshot yields an empty plan rather than throwing", function()
	local EPA = fresh()
	for _, bad in ipairs({ {}, { groups = {} } }) do
		local plan = EPA.plan.build(bad, EPA.session, EPA.config)
		T.eq(type(plan), "table")
		T.eq(next(plan.groups), nil)
	end
	T.eq(type(EPA.plan.build(nil, EPA.session, EPA.config).groups), "table")
end)

T.test("the plan summarises itself for the debug log", function()
	local EPA = fresh()
	local plan = EPA.plan.build(world(STANDARD), EPA.session, EPA.config)
	local line = EPA.plan.summary(plan)

	T.eq(type(line), "string")
	T.truthy(#line > 0)
	T.truthy(line:find("fix", 1, true), "the summary names the jobs allocated")
end)
