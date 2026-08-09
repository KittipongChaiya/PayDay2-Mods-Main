-- Enhanced Police AI :: the engine boundary
--
-- snapshot is the only module allowed to touch the live game, and it is read-only.
-- Two things are asserted here above all: it never writes to what it reads, and it
-- yields plain values -- no engine references leak into the decision core, which is
-- what keeps that core pure, deterministic and testable.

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
	mock.load("runtime/snapshot.lua")
	return _G.EnhancedPoliceAI
end

-- Two rooms, crew in the far one, two squads in the near one.
local function battlefield()
	local near = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local far = mock.area(2, { pos = mock.pos(1000, 0, 0) })
	mock.link_areas(near, far)

	local crew = mock.criminal("crew_a", { pos = mock.pos(1000, 0, 0), nav_seg = 2, area = far })
	far.criminal.units.crew_a = crew

	local rifles = mock.group(1, {
		area = near,
		units = {
			cop_1 = mock.cop("cop_1", { rank = 2, tactics = { "ranged_fire", "provide_coverfire" } }),
			cop_2 = mock.cop("cop_2", { rank = 1 }),
		},
		in_place_t = 5,
	})
	local shotguns = mock.group(2, {
		area = near,
		units = { cop_3 = mock.cop("cop_3", { rank = 3, tactics = { "charge", "flank" } }) },
	})

	near.police.units.cop_1 = rifles.units.cop_1
	near.police.units.cop_3 = shotguns.units.cop_3

	return mock.besiege_state(mock.besiege_class(), {
		t = 100,
		groups = { [1] = rifles, [2] = shotguns },
		criminals = { crew_a = crew },
		target_areas = { far },
	}), { near = near, far = far, crew = crew }
end

T.test("the snapshot carries the assault context the core needs", function()
	local EPA = fresh()
	local state = battlefield()

	local snap = EPA.snapshot.capture(state)

	T.eq(snap.t, 100)
	T.eq(snap.phase, "sustain")
	T.eq(snap.assault_number, 1)
	T.eq(type(snap.groups), "table")
	T.eq(type(snap.criminals), "table")
	T.eq(type(snap.areas), "table")
end)

T.test("capture never writes to the live state it reads", function()
	local EPA = fresh()
	local state = battlefield()
	local before = mock.deep_copy(state)

	EPA.snapshot.capture(state)

	T.deep_eq(state, before, "the snapshot mutated the game state it was reading")
end)

T.test("no engine reference survives into the snapshot", function()
	local EPA = fresh()
	local state = battlefield()

	local snap = EPA.snapshot.capture(state)

	local function assert_plain(v, path, depth)
		local kind = type(v)
		T.truthy(kind ~= "userdata" and kind ~= "function",
			"a " .. kind .. " leaked into the snapshot at " .. path)
		if kind == "table" and depth < 6 then
			T.eq(getmetatable(v), nil, "a table with a metatable leaked at " .. path)
			for k, sub in pairs(v) do assert_plain(sub, path .. "." .. tostring(k), depth + 1) end
		end
	end
	assert_plain(snap, "snap", 0)
end)

T.test("squads are captured with their leader's tactics and their objective", function()
	local EPA = fresh()
	local state = battlefield()

	local snap = EPA.snapshot.capture(state)
	local g1 = snap.groups[1]

	T.eq(g1.id, 1)
	T.eq(g1.unit_count, 2)
	T.eq(g1.leader_key, "cop_1", "the highest-ranked unit is the leader")
	T.deep_eq(g1.tactics, { "ranged_fire", "provide_coverfire" })
	T.truthy(g1.tactics_map.ranged_fire, "the tactics map is derived for lookups")
	T.eq(g1.in_place_t, 5)
	T.eq(g1.objective.type, "assault_area")
	T.eq(g1.area_id, 1, "the squad's objective area is identified by id, not by reference")
end)

T.test("squads are returned in a deterministic order", function()
	local EPA = fresh()
	local state = battlefield()

	local first = EPA.snapshot.capture(state)
	local second = EPA.snapshot.capture(state)

	T.deep_eq(first.group_order, second.group_order, "iteration order is stable across captures")
	T.deep_eq(first.group_order, { 1, 2 }, "and sorted, not whatever pairs() gave")
end)

T.test("crew members are captured with position, status and area", function()
	local EPA = fresh()
	local state = battlefield()

	local snap = EPA.snapshot.capture(state)
	local crew = snap.criminals.crew_a

	T.truthy(crew, "the crew member is present")
	T.eq(crew.status, nil, "an active player has no status")
	T.truthy(crew.active, "and is marked active")
	T.eq(crew.pos.x, 1000, "the position is plain numbers")
	-- register_criminal stores the area on the record (groupaistatebase.lua:1588),
	-- so it is read directly rather than matched against a representative segment.
	T.eq(crew.area_id, 2)
	T.eq(crew.engaged_force, 0, "the engine's own engagement count is carried")
end)

T.test("a downed or deployable crew entry is captured but not counted as active", function()
	local EPA = fresh()
	local state, world = battlefield()
	local downed = mock.criminal("crew_b", { status = "bleedout", nav_seg = 2, area = world.far })
	local bag = mock.criminal("ammo_1", { is_deployable = true, nav_seg = 2, area = world.far })
	state._criminals.crew_b = downed
	state._criminals.ammo_1 = bag
	world.far.criminal.units.crew_b = downed
	world.far.criminal.units.ammo_1 = bag

	local snap = EPA.snapshot.capture(state)

	T.falsy(snap.criminals.crew_b.active, "a downed player is not an active threat")
	T.falsy(snap.criminals.ammo_1.active, "nor is a deployable")
	T.eq(snap.active_criminal_count, 1, "only the standing player counts")
end)

T.test("areas are captured with their neighbours and occupancy", function()
	local EPA = fresh()
	local state = battlefield()

	local snap = EPA.snapshot.capture(state)

	T.truthy(snap.areas[1], "the squad's area is captured")
	T.truthy(snap.areas[2], "so is the area holding the crew")
	T.eq(snap.areas[2].criminal_count, 1)
	T.eq(snap.areas[1].police_count, 2)
	T.deep_eq(snap.areas[1].neighbours, { 2 }, "neighbours are ids, sorted")
	T.falsy(snap.areas[1].has_criminals)
	T.truthy(snap.areas[2].has_criminals)
end)

T.test("the grenade window state is captured", function()
	local EPA = fresh()
	local state = battlefield()
	state._task_data.assault.use_smoke = true
	state._task_data.assault.use_smoke_timer = 88

	local snap = EPA.snapshot.capture(state)

	T.truthy(snap.grenades.available)
	T.eq(snap.grenades.timer, 88)
	T.eq(snap.grenades.min_interval, 25,
		"vanilla's own grenade cooldown floor is carried into the snapshot")
end)

T.test("a state missing pieces degrades that signal, not the capture", function()
	local EPA = fresh()
	local state = mock.besiege_state(mock.besiege_class(), {})
	state._groups = {
		[1] = { id = 1, has_spawned = true, units = {}, objective = { type = "assault_area" } },
	}
	state._criminals = nil

	local snap = EPA.snapshot.capture(state)

	T.truthy(snap, "the capture still produced a snapshot")
	T.eq(snap.active_criminal_count, 0, "a missing crew table reads as no crew")
	T.eq(snap.groups[1].unit_count, 0, "an empty squad is captured as empty")
	T.eq(snap.groups[1].leader_key, nil)
	T.deep_eq(snap.groups[1].tactics, {}, "a squad with no tactics gets an empty list")
end)

T.test("squads that have not spawned or are not assaulting are skipped", function()
	local EPA = fresh()
	local state = battlefield()
	state._groups[1].has_spawned = false
	state._groups[2].objective.type = "recon_area"

	local snap = EPA.snapshot.capture(state)

	T.eq(snap.groups[1], nil, "an unspawned squad has nothing to shape")
	T.eq(snap.groups[2], nil, "a recon squad is not part of the assault")
	T.eq(#snap.group_order, 0)
end)

T.test("the capture stops at the configured budget and says so", function()
	local EPA = fresh()
	EPA.config.set("budget_groups", 4)
	local state = battlefield()
	for id = 3, 12 do
		state._groups[id] = mock.group(id, { units = { ["c" .. id] = mock.cop("c" .. id) } })
	end

	local snap = EPA.snapshot.capture(state)

	T.eq(#snap.group_order, 4, "no more squads than the budget allows")
	T.truthy(snap.truncated, "and the snapshot admits it is partial")
end)

T.test("an untruncated capture is not marked truncated", function()
	local EPA = fresh()
	local snap = EPA.snapshot.capture(battlefield())
	T.falsy(snap.truncated)
end)
