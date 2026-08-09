-- Enhanced Police AI :: I10 -- the fault fuse
--
-- Every hook body runs inside engine code, in the middle of the AI director's
-- assault cycle. An error thrown there is a crash there. So nothing the mod does
-- may escape, and a fault that will clearly repeat must disable itself rather than
-- fire on every cycle for the rest of the heist.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "core/capabilities.lua",
		"core/budget.lua", "core/session.lua", "tactics/threat.lua", "tactics/roles.lua",
		"tactics/regroup.lua", "tactics/coordination.lua", "tactics/pacing.lua",
		"tactics/suppression.lua", "tactics/plan.lua", "runtime/snapshot.lua",
		"runtime/tactics_map.lua", "runtime/shaping.lua", "runtime/controller.lua",
	}) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function live_state()
	local a1 = mock.area(1, { pos = mock.pos(0, 0, 0) })
	local a3 = mock.area(3, { pos = mock.pos(900, 0, 0) })
	a1.neighbours[3] = a3 ; a3.neighbours[1] = a1

	local crew = mock.criminal("crew_a", { pos = mock.pos(900, 0, 0), nav_seg = 3, area = a3 })
	a3.criminal.units.crew_a = crew

	local groups = {}
	for id = 1, 2 do
		-- Squad 2 is shield+charge: the one combination the mod still narrows, so
		-- there is always an edit for the restore assertions to observe.
		local tactics = id == 1 and { "ranged_fire", "provide_coverfire" }
			or { "shield", "charge", "provide_support" }
		local map = {}
		for _, n in ipairs(tactics) do map[n] = true end
		local leader = mock.cop("lead_" .. id, { rank = 3, tactics = tactics, tactics_map = map })
		groups[id] = mock.group(id, { area = a1, units = { ["lead_" .. id] = leader }, in_place_t = 190 })
		a1.police.units["lead_" .. id] = leader
	end

	return mock.besiege_state(mock.besiege_class(), {
		t = 200, groups = groups, criminals = { crew_a = crew },
		target_areas = { a3 }, use_smoke = true,
	})
end

T.test("a healthy cycle reports what it did", function()
	local EPA = fresh()
	local result = EPA.controller.cycle(live_state())

	T.truthy(result.ran, "the cycle ran")
	T.eq(result.tier, EPA.budget.TIER.FULL)
	T.truthy(result.report.writes > 0)
end)

T.test("a throwing stage never escapes into engine code", function()
	local EPA = fresh()
	EPA.snapshot.capture = function() error("simulated engine fault") end

	local ok, result = pcall(EPA.controller.cycle, live_state())

	T.truthy(ok, "the fault was contained; an error here would be a crash in the director")
	T.falsy(result.ran)
	T.truthy(result.fault, "and it was recorded as a fault")
end)

T.test("a repeating fault disables that subsystem for the session", function()
	local EPA = fresh()
	EPA.shaping.apply = function() error("simulated fault") end

	for _ = 1, EPA.session.FAULT_LIMIT do EPA.controller.cycle(live_state()) end

	T.truthy(EPA.session.is_fused("shaping"), "the fuse blew")

	-- Once fused, the faulting stage is not attempted again at all.
	local reached = false
	EPA.shaping.apply = function() reached = true end
	EPA.controller.cycle(live_state())
	T.falsy(reached, "a fused subsystem is not retried for the rest of the heist")
end)

T.test("an isolated fault does not blow the fuse", function()
	local EPA = fresh()
	local real = EPA.shaping.apply
	EPA.shaping.apply = function() error("one-off") end
	EPA.controller.cycle(live_state())

	EPA.shaping.apply = real
	EPA.controller.cycle(live_state())

	T.falsy(EPA.session.is_fused("shaping"), "a fluke is survived, not punished")
	T.eq(EPA.session.faults.shaping, 0, "and the count is cleared by the next good cycle")
end)

T.test("a fused write side leaves the game exactly vanilla", function()
	local EPA = fresh()
	EPA.shaping.apply = function() error("simulated fault") end
	for _ = 1, EPA.session.FAULT_LIMIT do EPA.controller.cycle(live_state()) end

	local state = live_state()
	local before = mock.deep_copy(state)
	EPA.controller.cycle(state)

	T.deep_eq(state, before, "with the writer fused, nothing is written at all")
end)

T.test("an overloaded battlefield stands down without faulting", function()
	local EPA = fresh()
	EPA.config.set("budget_groups", 4)
	local state = live_state()
	for id = 3, 40 do
		state._groups[id] = mock.group(id, { units = { ["c" .. id] = mock.cop("c" .. id) } })
	end
	local before = mock.deep_copy(state)

	local result = EPA.controller.cycle(state)

	T.eq(result.tier, EPA.budget.TIER.VANILLA)
	T.falsy(result.fault, "standing down is not a fault")
	T.deep_eq(state, before, "and nothing was written")
end)

T.test("a dormant cycle does no work and reports why", function()
	local EPA = fresh()
	local state = live_state()
	state._task_data.assault.phase = "fade"

	local result = EPA.controller.cycle(state)

	T.falsy(result.ran)
	T.truthy(tostring(result.reason):find("fade", 1, true))
end)

T.test("going dormant restores everything the assault edited", function()
	local EPA = fresh()
	local state = live_state()
	EPA.controller.cycle(state)
	T.truthy(EPA.tactics_map.edited_count(EPA.session) > 0, "the cycle edited units")

	state._task_data.assault.phase = "fade"
	EPA.controller.cycle(state)

	T.eq(EPA.tactics_map.edited_count(EPA.session), 0,
		"the transition to dormant put every unit back")
end)

T.test("restoration on the dormant transition happens once, not every cycle", function()
	local EPA = fresh()
	local state = live_state()
	EPA.controller.cycle(state)

	state._task_data.assault.phase = "fade"
	EPA.controller.cycle(state)
	local calls = 0
	local real = EPA.shaping.restore
	EPA.shaping.restore = function(...) calls = calls + 1 return real(...) end
	EPA.controller.cycle(state)

	T.eq(calls, 0, "an already-dormant cycle has nothing to restore")
end)

T.test("a fault during restoration is contained too", function()
	local EPA = fresh()
	local state = live_state()
	EPA.controller.cycle(state)
	EPA.shaping.restore = function() error("simulated fault") end

	state._task_data.assault.phase = "fade"
	local ok = pcall(EPA.controller.cycle, state)

	T.truthy(ok, "a fault while standing down is not a crash while standing down")
end)
