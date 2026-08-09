-- Enhanced Police AI :: threat evaluation
--
-- Pure scoring over a snapshot. The point of it is target priority: pressure
-- should go to whoever is actually carrying the fight, not to whoever happens to
-- be nearest. These tests pin the orderings that claim depends on, rather than
-- the exact numbers, which are free to be retuned.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
	mock.load("tactics/threat.lua")
	return _G.EnhancedPoliceAI.threat
end

-- A minimal snapshot: two areas, and whatever crew the test puts in them.
local function snap_with(criminals, opts)
	opts = opts or {}
	local snap = {
		t = 0,
		areas = {
			[1] = { id = 1, pos = { x = 0, y = 0, z = 0 }, criminal_count = 0, police_count = 4, neighbours = { 2 } },
			[2] = { id = 2, pos = { x = 900, y = 0, z = 0 }, criminal_count = 0, police_count = 0, neighbours = { 1 } },
		},
		criminals = {},
		criminal_order = {},
		active_criminal_count = 0,
		target_area_id = opts.target_area_id or 2,
		groups = {}, group_order = {},
	}
	for _, c in ipairs(criminals) do
		snap.criminals[c.key] = c
		snap.criminal_order[#snap.criminal_order + 1] = c.key
		local area = snap.areas[c.area_id]
		if area then area.criminal_count = area.criminal_count + 1 end
		if c.active then snap.active_criminal_count = snap.active_criminal_count + 1 end
	end
	return snap
end

local function crew(key, o)
	o = o or {}
	return {
		key = key,
		active = o.active ~= false or nil,
		status = o.status,
		is_deployable = o.is_deployable,
		engaged_force = o.engaged_force or 0,
		area_id = o.area_id or 2,
		pos = { x = o.x or 900, y = 0, z = 0 },
	}
end

T.test("a downed player is worth far less than a standing one", function()
	local TH = fresh()
	local snap = snap_with({
		crew("standing"),
		crew("downed", { active = false, status = "bleedout" }),
	})

	T.lt(TH.score_criminal(snap.criminals.downed, snap), TH.score_criminal(snap.criminals.standing, snap),
		"pressure belongs on the player still fighting")
end)

T.test("a deployable scores nothing at all", function()
	local TH = fresh()
	local snap = snap_with({ crew("ammo", { active = false, is_deployable = true }) })
	T.eq(TH.score_criminal(snap.criminals.ammo, snap), 0, "an ammo bag is not a target")
end)

T.test("an isolated player outranks one standing with the rest of the crew", function()
	local TH = fresh()
	local snap = snap_with({
		crew("lone", { area_id = 1 }),
		crew("packed_a", { area_id = 2 }),
		crew("packed_b", { area_id = 2 }),
		crew("packed_c", { area_id = 2 }),
	})

	T.lt(TH.score_criminal(snap.criminals.packed_a, snap), TH.score_criminal(snap.criminals.lone, snap),
		"a player cut off from support is the opportunity")
end)

T.test("a player nobody is engaging outranks one already under pressure", function()
	local TH = fresh()
	local snap = snap_with({
		crew("free", { engaged_force = 0 }),
		crew("swamped", { engaged_force = 6 }),
	})

	T.lt(TH.score_criminal(snap.criminals.swamped, snap), TH.score_criminal(snap.criminals.free, snap),
		"the crew member still free to work is the one worth pressuring")
end)

T.test("a player contesting the assault objective outranks one away from it", function()
	local TH = fresh()
	local snap = snap_with({
		crew("on_objective", { area_id = 2 }),
		crew("off_objective", { area_id = 1 }),
	}, { target_area_id = 2 })

	-- Both are alone in their area, so isolation cannot be what separates them.
	T.lt(TH.score_criminal(snap.criminals.off_objective, snap),
		TH.score_criminal(snap.criminals.on_objective, snap),
		"the objective is where the fight is")
end)

T.test("scores stay inside a bounded range however extreme the inputs", function()
	local TH = fresh()
	local snap = snap_with({
		crew("extreme", { engaged_force = -50, area_id = 1 }),
		crew("normal"),
	})
	for _, key in ipairs(snap.criminal_order) do
		local s = TH.score_criminal(snap.criminals[key], snap)
		T.lte(0, s, key .. " is not negative")
		T.lte(s, 1, key .. " is bounded above")
	end
end)

T.test("ranking is by score and breaks ties deterministically", function()
	local TH = fresh()
	local snap = snap_with({ crew("zulu"), crew("alpha"), crew("mike") })

	local first = TH.rank_criminals(snap)
	local second = TH.rank_criminals(snap)

	T.deep_eq(first, second, "the ranking is stable across calls")
	T.deep_eq(first, { "alpha", "mike", "zulu" }, "identical scores fall back to a stable key order")
end)

T.test("ranking omits crew who are not targets at all", function()
	local TH = fresh()
	local snap = snap_with({
		crew("standing"),
		crew("bag", { active = false, is_deployable = true }),
	})

	T.deep_eq(TH.rank_criminals(snap), { "standing" }, "only real targets are ranked")
end)

T.test("the primary target is the highest ranked crew member", function()
	local TH = fresh()
	local snap = snap_with({
		crew("pinned", { engaged_force = 6 }),
		crew("working", { engaged_force = 0 }),
	})

	T.eq(TH.primary_target(snap), "working")
end)

T.test("an empty battlefield has no primary target and does not throw", function()
	local TH = fresh()
	T.eq(TH.primary_target(snap_with({})), nil)
	T.deep_eq(TH.rank_criminals(snap_with({})), {})
	T.eq(TH.primary_target(nil), nil)
end)

T.test("area danger rises with the crew holding it", function()
	local TH = fresh()
	local snap = snap_with({ crew("a", { area_id = 2 }), crew("b", { area_id = 2 }) })

	T.lt(TH.score_area(snap.areas[1], snap), TH.score_area(snap.areas[2], snap),
		"the room with the crew in it is the dangerous one")
	T.lte(TH.score_area(snap.areas[2], snap), 1, "area danger is bounded")
	T.eq(TH.score_area(nil, snap), 0, "a missing area is not dangerous, it is unknown")
end)

T.test("scoring the same snapshot twice gives identical results", function()
	local TH = fresh()
	local snap = snap_with({ crew("a", { engaged_force = 2 }), crew("b", { area_id = 1 }) })

	for _, key in ipairs(snap.criminal_order) do
		T.eq(TH.score_criminal(snap.criminals[key], snap), TH.score_criminal(snap.criminals[key], snap),
			key .. " scores identically on a repeat call")
	end
end)
