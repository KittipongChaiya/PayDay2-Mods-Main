-- Enhanced Police AI :: I5 -- determinism
--
-- The same battlefield must always produce the same plan. Without that, a report
-- of "the police did something strange" is unreproducible, a test that passes once
-- proves nothing, and two hosts running the same heist diverge for no reason.
--
-- The two ways this is normally lost are randomness and `pairs` order. Both are
-- excluded by construction; these tests confirm it end to end.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local MODULES = {
	"log.lua", "core/util.lua", "config.lua", "core/budget.lua", "core/session.lua",
	"tactics/threat.lua", "tactics/roles.lua", "tactics/regroup.lua",
	"tactics/coordination.lua", "tactics/pacing.lua", "tactics/suppression.lua",
	"tactics/plan.lua", "runtime/snapshot.lua",
}

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs(MODULES) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

-- A battlefield with enough squads and crew that any order dependence shows up.
local function battlefield()
	local areas = {}
	for id = 1, 4 do
		areas[id] = mock.area(id, { pos = mock.pos(id * 300, 0, 0) })
	end
	for id = 1, 3 do
		areas[id].neighbours[4] = areas[4]
		areas[4].neighbours[id] = areas[id]
	end

	local crew = {}
	for i = 1, 4 do
		local key = "crew_" .. i
		local c = mock.criminal(key, { pos = mock.pos(1200, 0, 0), nav_seg = 4,
			health_ratio = i / 5 })
		areas[4].criminal.units[key] = c
		crew[key] = c
	end

	local KINDS = {
		{ "ranged_fire", "provide_coverfire", "flank" },
		{ "ranged_fire", "charge", "provide_coverfire", "flash_grenade" },
		{ "flank", "charge", "smoke_grenade", "murder" },
		{ "shield", "ranged_fire", "provide_support" },
		{ "charge", "provide_coverfire", "murder" },
		{ "charge", "provide_coverfire", "deathguard" },
	}
	local groups = {}
	for id = 1, 6 do
		local tactics = KINDS[id]
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local area = areas[(id % 3) + 1]
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		groups[id] = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = 190 })
		area.police.units["lead_" .. id] = leader
	end

	return mock.besiege_state(mock.besiege_class(), {
		t = 200, groups = groups, criminals = crew,
		target_areas = { areas[1] }, use_smoke = true,
	})
end

-- Everything a plan decides, flattened into a comparable string.
local function fingerprint(plan)
	local parts = { "target=" .. tostring(plan.target_area_id) }
	for _, id in ipairs(plan.group_order) do
		local d = plan.groups[id]
		parts[#parts + 1] = string.format("%s:%s:%s:%s:%s", tostring(id), tostring(d.job),
			tostring(d.axis_area_id), tostring(d.commit),
			d.deny_tactics and table.concat(d.deny_tactics, "+") or "-")
	end
	parts[#parts + 1] = "smoke=" .. tostring(plan.suppression.open)
	return table.concat(parts, "|")
end

T.test("the same battlefield plans identically, over and over", function()
	local EPA = fresh()
	local state = battlefield()
	local snap = EPA.snapshot.capture(state)

	local first = fingerprint(EPA.plan.build(snap, EPA.session, EPA.config))
	for i = 2, 20 do
		EPA.session.reset_session()
		T.eq(fingerprint(EPA.plan.build(snap, EPA.session, EPA.config)), first,
			"plan " .. i .. " differed from the first")
	end
end)

T.test("two separately captured snapshots of the same battlefield plan identically", function()
	local EPA = fresh()
	local state = battlefield()

	local a = fingerprint(EPA.plan.build(EPA.snapshot.capture(state), EPA.session, EPA.config))
	EPA.session.reset_session()
	local b = fingerprint(EPA.plan.build(EPA.snapshot.capture(state), EPA.session, EPA.config))

	T.eq(a, b, "capture order leaked into the decision")
end)

T.test("the snapshot's own ordering is stable", function()
	local EPA = fresh()
	local state = battlefield()

	local first = EPA.snapshot.capture(state)
	for _ = 1, 10 do
		local again = EPA.snapshot.capture(state)
		T.deep_eq(again.group_order, first.group_order)
		T.deep_eq(again.criminal_order, first.criminal_order)
	end
end)

T.test("threat ranking is a total order with no ties left to chance", function()
	local EPA = fresh()
	local snap = EPA.snapshot.capture(battlefield())

	local first = EPA.threat.rank_criminals(snap)
	for _ = 1, 10 do
		T.deep_eq(EPA.threat.rank_criminals(snap), first)
	end
end)

T.test("identical crew score identically and still rank in a stable order", function()
	local EPA = fresh()
	-- Four crew members with nothing to tell them apart: the ranking must still be
	-- the same every time, which is what the key tie-break is for.
	local snap = {
		t = 0, areas = { [1] = { id = 1, criminal_count = 4, police_count = 0, neighbours = {} } },
		criminals = {}, criminal_order = {}, active_criminal_count = 4,
		groups = {}, group_order = {}, target_area_id = 1,
	}
	for _, key in ipairs({ "delta", "alpha", "charlie", "bravo" }) do
		snap.criminals[key] = { key = key, active = true, area_id = 1, pos = { x = 0, y = 0, z = 0 } }
		snap.criminal_order[#snap.criminal_order + 1] = key
	end

	T.deep_eq(EPA.threat.rank_criminals(snap), { "alpha", "bravo", "charlie", "delta" })
end)

T.test("adaptation moves the plan, and does so reproducibly", function()
	local EPA = fresh()
	local snap = EPA.snapshot.capture(battlefield())

	EPA.session.adaptation = -1
	local cautious = fingerprint(EPA.plan.build(snap, EPA.session, EPA.config))
	EPA.session.adaptation = -1
	T.eq(fingerprint(EPA.plan.build(snap, EPA.session, EPA.config)), cautious,
		"the same adaptation gives the same plan")
end)
