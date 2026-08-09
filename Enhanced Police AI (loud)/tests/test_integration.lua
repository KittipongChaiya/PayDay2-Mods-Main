-- Enhanced Police AI :: production bootstrap, end to end
--
-- Every other test file loads modules by hand, in an order chosen by the test.
-- That is exactly how a load-order fault survives a green suite: the tests build a
-- module graph that only exists in tests. This file uses the real lua/init.lua,
-- installs the real hooks, and drives a real director tick -- so the mod is
-- exercised in the shape it actually ships in, and nothing else.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

local function boot()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")
	local EPA = _G.EnhancedPoliceAI
	EPA.config.reset()
	EPA.session.reset_session()
	return EPA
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
		{ "ranged_fire", "provide_coverfire", "provide_support" },
		{ "charge", "provide_coverfire", "deathguard", "flash_grenade" },
		{ "ranged_fire", "provide_coverfire", "flank", "flash_grenade" },
	}
	local groups = {}
	for id = 1, 3 do
		local tactics = KINDS[id]
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local area = id == 3 and a2 or a1
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		groups[id] = mock.group(id, { area = area, units = { ["lead_" .. id] = leader }, in_place_t = 170 })
		area.police.units["lead_" .. id] = leader
	end

	return mock.besiege_state(class, {
		t = 200, groups = groups, criminals = { crew_a = crew },
		target_areas = { a3 }, use_smoke = true, phase = "sustain",
	})
end

T.test("the shipped module order actually resolves -- no module captures a nil sibling", function()
	local EPA = boot()

	T.eq(EPA._load_failures, 0, "modules failed: " .. table.concat(EPA._load_failed_names or {}, ", "))

	-- The fault this file exists for: a module that captured a sibling before it
	-- was loaded holds nil forever, and only fails when the code path is reached.
	local snap = {
		t = 0, group_order = {}, groups = {}, criminals = {}, criminal_order = {},
		active_criminal_count = 1, areas = {}, target_area_id = 1,
		grenades = { available = false, timer = 0, min_interval = 25 },
		counts = { groups_total = 0, criminals_total = 1, areas = 0 },
	}

	local ok, err = pcall(EPA.coordination.allocate, snap, EPA.session, EPA.config)
	T.truthy(ok, "coordination.allocate: " .. tostring(err))

	ok, err = pcall(EPA.plan.build, snap, EPA.session, EPA.config)
	T.truthy(ok, "plan.build: " .. tostring(err))
end)

T.test("a full cycle runs through the production bootstrap without faulting", function()
	local EPA = boot()
	local g = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	T.truthy(EPA.hooks.install(g), "hooks installed")

	local state = battlefield(g.GroupAIStateBesiege)
	state:_upd_assault_task()

	T.truthy(EPA.session.active, "the gate opened")
	T.eq(EPA.session.cycle, 1, "one cycle ran")
	for _, name in ipairs({ "cycle", "snapshot", "plan", "shaping" }) do
		T.falsy(EPA.session.is_fused(name), name .. " faulted during a normal cycle")
		T.eq(EPA.session.faults[name] or 0, 0, name .. " recorded a fault")
	end
end)

T.test("repeated cycles never blow a fuse", function()
	local EPA = boot()
	local g = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	EPA.hooks.install(g)

	local state = battlefield(g.GroupAIStateBesiege)
	for _ = 1, 30 do
		state._t = state._t + 2
		state:_upd_assault_task()
	end

	for name in pairs(EPA.session.fused) do
		T.falsy(EPA.session.fused[name], name .. " fused during a normal assault")
	end
	T.truthy(EPA.session.cycle >= 30, "every tick ran a cycle")
end)

T.test("the selftest reports a healthy mod after a real cycle", function()
	local EPA = boot()
	local g = {
		Hooks = mock.make_hooks(),
		GroupAIStateBesiege = mock.besiege_class(),
		GroupAIStateBase = mock.base_class(),
	}
	EPA.hooks.install(g)
	_G.managers = { groupai = { state = function() return battlefield(g.GroupAIStateBesiege) end } }

	local state = battlefield(g.GroupAIStateBesiege)
	state:_upd_assault_task()

	local report = EPA.selftest()
	T.truthy(report.ok, "problems: " .. table.concat(report.problems, "; "))
	T.truthy(report.hooks_installed)
end)
