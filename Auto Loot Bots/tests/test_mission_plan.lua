-- Auto Loot Bots :: unit tests for the mission planner (v5 planning)
--
-- The planner reads the world model and decomposes "run this heist" into an
-- ordered list of steps. The single most important property, asserted below and
-- worth stating plainly: IT ISSUES NOTHING. It publishes a plan; whether anyone
-- acts on it is V5.3's decision. A planner that quietly started giving orders
-- would be a behaviour change smuggled into a read-only phase.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("planning/htn.lua")
	mock.load("planning/mission_plan.lua")
	return _G.AutoLootBots
end

-- Stand the world model up with a given mission situation.
local function situation(ALB, opts)
	opts = opts or {}
	ALB.world_model = {
		snapshot = function()
			return {
				in_heist = opts.in_heist ~= false,
				t = 0,
				loud = opts.loud ~= false,
				mode = opts.loud == false and "stealth" or "loud",
				threat = { level = opts.threat or "safe", intensity = 0 },
				team = {
					allies = {}, players = {}, bots = {},
					downed = opts.downed or {},
					available = {}, carrying = {},
					bot_count = opts.bots or 3,
					downed_count = #(opts.downed or {}),
				},
				loot = { loose = opts.loose or 0, has_work = (opts.loose or 0) > 0 },
				escape = { available = opts.escape == true, kinds = {} },
				nav_ready = true,
				dests = opts.dests or 0,
			}
		end,
	}
end

local function plan_of(ALB)
	return ALB.htn.names(ALB.mission_plan:steps())
end

-- Stub the drills manager as the real one presents itself: a list of records
-- AND the predicate that classifies them. Stubbing only half of that interface
-- is how a test can silently assert nothing.
local function jammed_drill(ALB)
	ALB.drills = {
		list = function() return {
			{ key = "d1", pos = {}, state = { jammed = true, done = false } },
		} end,
		needs_attention = function(state)
			return (state and state.jammed and not state.done) and true or false
		end,
	}
end

--== state construction (pure) ===============================================

T.test("build_state reads the mission situation off the snapshot", function()
	local ALB = load()
	situation(ALB, { loose = 4, dests = 2, escape = true, threat = "high", downed = { {} } })
	local st = ALB.mission_plan.build_state(ALB.world_model:snapshot(), { drills_pending = 1 })
	T.eq(st.loose, 4)
	T.eq(st.dests, 2)
	T.eq(st.escape_available, true)
	T.eq(st.threat, "high")
	T.eq(st.downed, 1)
	T.eq(st.drills_pending, 1)
	T.eq(st.bots, 3)
end)

T.test("build_state tolerates a bare snapshot", function()
	local ALB = load()
	local st = ALB.mission_plan.build_state({}, nil)
	T.eq(st.loose, 0)
	T.eq(st.downed, 0)
	T.eq(st.escape_available, false)
	T.eq(st.threat, "safe")
end)

--== the built-in domain =====================================================

T.test("a calm empty map plans nothing to do", function()
	local ALB = load()
	situation(ALB, {})
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "")
end)

T.test("a downed teammate is planned for before anything else", function()
	local ALB = load()
	situation(ALB, { downed = { {} }, loose = 3, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "revive > collect_loot > deliver_loot")
end)

T.test("loose loot with a drop-off plans collect then deliver", function()
	local ALB = load()
	situation(ALB, { loose = 2, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot")
end)

T.test("loose loot with no drop-off yet plans staging instead of delivery", function()
	-- The anticipatory case: nowhere to secure bags yet, so gather them forward
	-- now rather than waiting for the escape to appear and starting from cold.
	local ALB = load()
	situation(ALB, { loose = 2, dests = 0 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > stage_loot")
end)

T.test("v5.7: even a heavy fight does not put combat in the plan", function()
	-- The planner used to insert a `defend` step at high threat. Nothing ever
	-- consumed it, and deciding to hold ground is combat planning -- which this mod
	-- delegates. A combat AI that wants to know the crew is under pressure reads
	-- ALB.api.danger(), which is a better answer than a step nobody executes.
	local ALB = load()
	situation(ALB, { threat = "high", loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot")
	T.falsy(ALB.mission_plan:has_step("defend"), "combat must not appear in the plan")
end)

T.test("the threat level is still published for whoever does own combat", function()
	-- Removing the step must not remove the SENSING: the state a provider reads is
	-- the same state the planner reduces the world to.
	local ALB = load()
	situation(ALB, { threat = "high", loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(ALB.mission_plan:state().threat, "high")
end)

T.test("a moderate fight does not divert the crew from the job", function()
	local ALB = load()
	situation(ALB, { threat = "medium", loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot")
end)

T.test("a jammed drill is planned as an objective step", function()
	local ALB = load()
	situation(ALB, {})
	jammed_drill(ALB)
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "fix_drill")
end)

T.test("an escape is only planned for once the loot is dealt with", function()
	local ALB = load()
	situation(ALB, { escape = true, loose = 2, dests = 1 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot",
		"leaving with bags still on the floor is not a plan")

	situation(ALB, { escape = true, loose = 0 })
	ALB.mission_plan:tick(1)
	T.eq(plan_of(ALB), "go_escape")
end)

T.test("the crew does not leave while somebody is down", function()
	local ALB = load()
	situation(ALB, { escape = true, loose = 0, downed = { {} } })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "revive")
end)

T.test("a full situation orders every concern the same way each time", function()
	local ALB = load()
	situation(ALB, { downed = { {} }, threat = "high", loose = 3, dests = 1, escape = true })
	jammed_drill(ALB)
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "revive > fix_drill > collect_loot > deliver_loot")
end)

--== the manager =============================================================

T.test("tick publishes the plan to the blackboard", function()
	local ALB = load()
	situation(ALB, { loose = 1, dests = 1 })
	ALB.mission_plan:tick(2)
	local fact = ALB.blackboard:get("mission_plan")
	T.truthy(fact)
	T.eq(fact.goal, "run_heist")
	T.eq(fact.t, 2)
	T.eq(#fact.steps, 2)
	T.eq(fact.state.loose, 1)
end)

T.test("the planner issues nothing -- it only proposes", function()
	-- The v5 phase gate in one assertion: nothing about this layer may touch a
	-- bot. If the planner ever gains an executor, this test must fail first.
	local ALB = load()
	situation(ALB, { loose = 3, dests = 1, downed = { {} } })
	local touched = false
	ALB.bots = { available = function() touched = true; return {} end }
	ALB.jobs = { start_pickup = function() touched = true end }
	ALB.tasks = { start = function() touched = true end }
	ALB.mission_plan:tick(0)
	T.falsy(touched, "the planner must not reach for bots, jobs or tasks")
	T.truthy(#ALB.mission_plan:steps() > 0, "...while still producing a plan")
end)

T.test("has_step answers whether a concern is in the current plan", function()
	local ALB = load()
	situation(ALB, { loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	T.truthy(ALB.mission_plan:has_step("collect_loot"))
	T.falsy(ALB.mission_plan:has_step("go_escape"))
end)

T.test("the plan is recomputed as the mission changes", function()
	local ALB = load()
	situation(ALB, { loose = 2, dests = 0 })
	ALB.mission_plan:tick(0)
	T.eq(plan_of(ALB), "collect_loot > stage_loot")
	situation(ALB, { loose = 2, dests = 1 })
	ALB.mission_plan:tick(1)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot",
		"an escape opening must change the plan, not be missed")
end)

T.test("tick does nothing outside a heist", function()
	local ALB = load()
	situation(ALB, { in_heist = false, loose = 5 })
	ALB.mission_plan:tick(0)
	T.falsy(ALB.blackboard:get("mission_plan"))
	T.eq(#ALB.mission_plan:steps(), 0)
end)

T.test("a disabled planner plans nothing and clears its fact", function()
	local ALB = load()
	situation(ALB, { loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	T.truthy(ALB.blackboard:get("mission_plan"))
	ALB.settings.mission_planning = false
	ALB.mission_plan:tick(1)
	T.falsy(ALB.blackboard:get("mission_plan"))
	T.eq(#ALB.mission_plan:steps(), 0)
end)

T.test("a throwing drill sensor costs that step, not the plan", function()
	local ALB = load()
	situation(ALB, { loose = 1, dests = 1 })
	ALB.drills = { list = function() error("boom") end }
	local ok = pcall(function() ALB.mission_plan:tick(0) end)
	T.truthy(ok)
	T.eq(plan_of(ALB), "collect_loot > deliver_loot")
end)

T.test("the planner survives an absent world model", function()
	local ALB = load()
	ALB.world_model = nil
	ALB.mission_plan:tick(0)
	T.eq(#ALB.mission_plan:steps(), 0)
end)

T.test("on_stop clears the plan so nothing leaks between heists", function()
	local ALB = load()
	situation(ALB, { loose = 1, dests = 1 })
	ALB.mission_plan:tick(0)
	ALB.mission_plan:on_stop()
	T.eq(#ALB.mission_plan:steps(), 0)
	T.falsy(ALB.blackboard:get("mission_plan"))
end)

T.test("the planner registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "mission_plan" then found = true end
	end
	T.truthy(found)
end)
