-- Enhanced Police AI :: I3 -- no spawning, no stat changes
--
-- The mod's promise is that it changes movement, timing and coordination and
-- nothing else. Two things would break that quietly: reaching a spawn API, and
-- writing to tweak_data. Both are asserted here against traps rather than by
-- reading the source, because a call added later would not re-read the source.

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

-- Every squad is spent, every squad is committed, grenades are up: the cycle that
-- touches the most levers, so the traps get the best chance to fire.
local function busy_state()
	local a1 = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local a2 = mock.area(2, { pos = mock.pos(500, 0, 0) })
	local a3 = mock.area(3, { pos = mock.pos(900, 0, 0) })
	a1.neighbours[3] = a3 ; a3.neighbours[1] = a1
	a2.neighbours[3] = a3 ; a3.neighbours[2] = a2

	local crew = {}
	for i = 1, 3 do
		local c = mock.criminal("crew_" .. i, { pos = mock.pos(900, 0, 0), nav_seg = 3 })
		a3.criminal.units["crew_" .. i] = c
		crew["crew_" .. i] = c
	end

	local KINDS = {
		{ "ranged_fire", "provide_coverfire", "flank" },
		{ "charge", "provide_coverfire", "flash_grenade", "deathguard" },
		{ "flank", "charge", "smoke_grenade", "murder" },
		{ "shield", "ranged_fire", "provide_support" },
		{ "charge", "provide_coverfire", "murder" },
	}
	local groups = {}
	for id = 1, 5 do
		local tactics = KINDS[id]
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local area = id % 2 == 0 and a2 or a1
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		groups[id] = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = 100 })
		area.police.units["lead_" .. id] = leader
	end

	return mock.besiege_state(mock.besiege_class(), {
		t = 200, groups = groups, criminals = crew, target_areas = { a1 }, use_smoke = true,
	})
end

T.test("a full cycle never reaches a spawn API", function()
	local EPA = fresh()
	local state = busy_state()

	-- The besiege class stand-in installs traps on every spawn entry point; the
	-- cycle raising is the failure, so it is run bare rather than under pcall.
	local snap = EPA.snapshot.capture(state)
	local plan = EPA.plan.build(snap, EPA.session, EPA.config)
	EPA.shaping.apply(plan, state, EPA.session)

	T.truthy(true, "no spawn trap fired")
end)

T.test("a full cycle never writes to tweak_data", function()
	local EPA = fresh()
	local state = busy_state()
	local before = mock.deep_copy(_G.tweak_data)

	local snap = EPA.snapshot.capture(state)
	EPA.shaping.apply(EPA.plan.build(snap, EPA.session, EPA.config), state, EPA.session)

	T.deep_eq(_G.tweak_data, before,
		"health, damage, spawn counts, force pool and phase durations are all in here")
end)

T.test("the assault's own pacing numbers are never written", function()
	local EPA = fresh()
	local state = busy_state()
	local task = state._task_data.assault
	local before = {
		phase = task.phase,
		phase_end_t = task.phase_end_t,
		force = task.force,
		force_spawned = task.force_spawned,
	}

	local snap = EPA.snapshot.capture(state)
	EPA.shaping.apply(EPA.plan.build(snap, EPA.session, EPA.config), state, EPA.session)

	T.eq(task.phase, before.phase, "the assault phase is the director's")
	T.eq(task.phase_end_t, before.phase_end_t, "so is how long it lasts")
	T.eq(task.force, before.force, "so is how many police it commits")
	T.eq(task.force_spawned, before.force_spawned)
end)

T.test("the mod defines no netmessage", function()
	local EPA = fresh()
	-- A custom netmessage would have to be registered through LuaNetworking or
	-- NetworkHelper; neither is ever touched, so neither is present.
	T.eq(rawget(_G, "LuaNetworking"), nil)
	T.eq(rawget(_G, "NetworkHelper"), nil)
	for _, key in ipairs({ "netmessage", "net", "sync" }) do
		T.eq(EPA[key], nil, "the mod has no '" .. key .. "' module")
	end
end)

T.test("the mod writes no save data beyond its own settings file", function()
	local EPA = fresh()
	T.truthy(EPA.config.save_file():find("enhanced_police_ai", 1, true),
		"the only file the mod writes is its settings")
	T.eq(EPA.session.save, nil, "session state is never persisted")
	T.eq(EPA.session.load, nil)
end)
