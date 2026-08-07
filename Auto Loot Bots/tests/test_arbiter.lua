-- Auto Loot Bots :: unit tests for goal arbitration (v5 planning)
--
-- The arbiter is the riskiest module in v5: it sits above the loot scheduler,
-- which is the most stable and most-tested system in the mod. So the tests come
-- in two halves.
--
-- The first half checks that it allocates sensibly -- proportionally, without
-- starving a goal, without handing a goal more bots than it has work for, and
-- deterministically (a budget that reshuffles every scan would have bots
-- swapping jobs forever).
--
-- The second half is the one that matters for shipping: with `goal_arbitration`
-- OFF, the mod must behave exactly as 4.1.0 did. Not "similarly" -- identically.
-- Those tests run the real coordinator against the same fixture twice, once with
-- no arbiter present at all and once with a disabled arbiter loaded, and compare
-- the assignments.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local exec_log

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("planning/assignment_solver.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	mock.load("planning/arbiter.lua")
	exec_log = {}
	return _G.AutoLootBots
end

local function bot(k) return { key = function() return k end } end

local function crew(...)
	local out = {}
	for _, k in ipairs({ ... }) do out[#out + 1] = bot(k) end
	return out
end

local function keys_of(list)
	local out = {}
	for i, b in ipairs(list or {}) do out[i] = b:key() end
	table.sort(out)
	return table.concat(out, ",")
end

--== scoring (pure) ==========================================================

local SOPTS = {
	loot_base = 10, loot_per_bag = 2, loot_bag_cap = 5, loot_escape_bonus = 8,
	loot_staging_factor = 0.5, loot_danger_factor = 0.6,
	task_base = 14, task_per_item = 6,
}

T.test("loot scores nothing when there are no loose bags", function()
	local ALB = load()
	T.eq(ALB.arbiter.score_goal("loot", { loose = 0, dests = 1 }, SOPTS), 0)
end)

T.test("loot scores higher the more bags are on the floor", function()
	local ALB = load()
	local A = ALB.arbiter
	local one = A.score_goal("loot", { loose = 1, dests = 1 }, SOPTS)
	local many = A.score_goal("loot", { loose = 4, dests = 1 }, SOPTS)
	T.truthy(many > one)
end)

T.test("the bag count stops adding value past a cap", function()
	-- Forty bags is not four times as urgent as ten; without a cap the loot goal
	-- would win every arbitration on a bank map forever.
	local ALB = load()
	local A = ALB.arbiter
	T.eq(A.score_goal("loot", { loose = 5, dests = 1 }, SOPTS),
		A.score_goal("loot", { loose = 40, dests = 1 }, SOPTS))
end)

T.test("an open escape makes loot more urgent", function()
	local ALB = load()
	local A = ALB.arbiter
	T.truthy(A.score_goal("loot", { loose = 2, dests = 1, escape_available = true }, SOPTS) >
		A.score_goal("loot", { loose = 2, dests = 1 }, SOPTS))
end)

T.test("loot with nowhere to deliver is worth less than loot with a drop-off", function()
	local ALB = load()
	local A = ALB.arbiter
	T.truthy(A.score_goal("loot", { loose = 3, dests = 0 }, SOPTS) <
		A.score_goal("loot", { loose = 3, dests = 1 }, SOPTS))
end)

T.test("heavy fighting discounts hauling", function()
	local ALB = load()
	local A = ALB.arbiter
	T.truthy(A.score_goal("loot", { loose = 3, dests = 1, threat = "high" }, SOPTS) <
		A.score_goal("loot", { loose = 3, dests = 1, threat = "safe" }, SOPTS))
end)

T.test("tasks score nothing when there is no pending work", function()
	local ALB = load()
	T.eq(ALB.arbiter.score_goal("tasks", { task_work = 0 }, SOPTS), 0)
end)

T.test("one jammed drill outbids a couple of loose bags", function()
	-- The reason the arbiter exists: a jammed drill halts the heist, while a bag
	-- is incremental. Today the loot scheduler runs first and takes every bot.
	local ALB = load()
	local A = ALB.arbiter
	local st = { loose = 2, dests = 1, task_work = 1 }
	T.truthy(A.score_goal("tasks", st, SOPTS) > A.score_goal("loot", st, SOPTS))
end)

T.test("an unknown goal scores zero rather than erroring", function()
	local ALB = load()
	T.eq(ALB.arbiter.score_goal("nonsense", { loose = 5 }, SOPTS), 0)
end)

--== allocation (pure) =======================================================

local function alloc(ALB, scores, caps, n)
	return ALB.arbiter.allocate(scores, caps, n)
end

T.test("every eligible goal gets at least one bot before any gets a second", function()
	-- Anti-starvation is the whole point: the drill must get somebody even while
	-- loot is scoring higher.
	local ALB = load()
	local q = alloc(ALB, { loot = 100, tasks = 5 }, { loot = 10, tasks = 10 }, 2)
	T.eq(q.loot, 1)
	T.eq(q.tasks, 1)
end)

T.test("spare bots go to the goal with the highest marginal value", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 100, tasks = 10 }, { loot = 10, tasks = 10 }, 4)
	T.eq(q.loot, 3)
	T.eq(q.tasks, 1)
	T.eq(q.loot + q.tasks, 4)
end)

T.test("a goal never receives more bots than it has work for", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 100, tasks = 10 }, { loot = 1, tasks = 1 }, 6)
	T.eq(q.loot, 1)
	T.eq(q.tasks, 1)
	T.eq(q.loot + q.tasks, 2, "the other four bots stay free for the behaviour layer")
end)

T.test("a goal with no work is allocated nothing even if it scores", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 100, tasks = 50 }, { loot = 5, tasks = 0 }, 3)
	T.eq(q.tasks, 0)
	T.eq(q.loot, 3)
end)

T.test("a goal scoring zero is allocated nothing even if it has work", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 0, tasks = 10 }, { loot = 5, tasks = 5 }, 3)
	T.eq(q.loot, 0)
	T.eq(q.tasks, 3)
end)

T.test("with fewer bots than goals the highest scorer is served first", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 5, tasks = 50 }, { loot = 5, tasks = 5 }, 1)
	T.eq(q.tasks, 1)
	T.eq(q.loot, 0)
end)

T.test("no bots means no allocation", function()
	local ALB = load()
	local q = alloc(ALB, { loot = 100, tasks = 100 }, { loot = 5, tasks = 5 }, 0)
	T.eq(q.loot, 0)
	T.eq(q.tasks, 0)
end)

T.test("allocation is deterministic for equal scores", function()
	-- A budget that reshuffles between two equally-good goals every scan would
	-- have bots swapping jobs forever and finishing neither.
	local ALB = load()
	local first = alloc(ALB, { loot = 10, tasks = 10 }, { loot = 5, tasks = 5 }, 3)
	for _ = 1, 20 do
		local again = alloc(ALB, { loot = 10, tasks = 10 }, { loot = 5, tasks = 5 }, 3)
		T.eq(again.loot, first.loot)
		T.eq(again.tasks, first.tasks)
	end
end)

--== partition (pure) ========================================================

T.test("partition hands each goal exactly its quota", function()
	local ALB = load()
	local pools = ALB.arbiter.partition({ "A", "B", "C", "D" }, { loot = 3, tasks = 1 })
	T.eq(#pools.loot, 3)
	T.eq(#pools.tasks, 1)
end)

T.test("no bot is given to two goals", function()
	local ALB = load()
	local pools = ALB.arbiter.partition({ "A", "B", "C" }, { loot = 2, tasks = 1 })
	local seen = {}
	for _, list in pairs(pools) do
		for _, k in ipairs(list) do
			T.falsy(seen[k], "bot " .. k .. " was allocated twice")
			seen[k] = true
		end
	end
end)

T.test("partition is stable across scans so bots do not swap jobs", function()
	local ALB = load()
	local a = ALB.arbiter.partition({ "A", "B", "C" }, { loot = 2, tasks = 1 })
	local b = ALB.arbiter.partition({ "C", "A", "B" }, { loot = 2, tasks = 1 })
	T.eq(table.concat(a.loot, ","), table.concat(b.loot, ","),
		"the same crew must partition the same way regardless of roster order")
end)

T.test("a quota larger than the crew simply takes what is there", function()
	local ALB = load()
	local pools = ALB.arbiter.partition({ "A" }, { loot = 5, tasks = 5 })
	T.eq(#pools.loot + #pools.tasks, 1)
end)

--== the manager =============================================================

local function situation(ALB, opts)
	opts = opts or {}
	ALB.world_model = { snapshot = function()
		return { in_heist = opts.in_heist ~= false, t = 0, loud = true,
			threat = { level = opts.threat or "safe", intensity = 0 },
			team = { allies = {}, players = {}, bots = {}, downed = {},
				available = {}, carrying = {}, bot_count = 4, downed_count = 0 },
			loot = { loose = opts.loose or 0, has_work = (opts.loose or 0) > 0 },
			escape = { available = opts.escape == true, kinds = {} },
			nav_ready = true, dests = opts.dests or 0 }
	end }
	ALB.mission_plan = { state = function()
		return { loose = opts.loose or 0, dests = opts.dests or 0,
			escape_available = opts.escape == true, downed = 0, bots = 4,
			threat = opts.threat or "safe", loud = true,
			drills_pending = opts.drills or 0 }
	end }
	ALB.bots = { available = function() return crew("A", "B", "C", "D") end }
	if opts.drills and opts.drills > 0 then
		ALB.tasks:register_type({
			id = "drill", enabled = true,
			candidates = function()
				local out = {}
				for i = 1, opts.drills do out[i] = { id = "d" .. i, resource = "d" .. i } end
				return out
			end,
			cost = function() return 1 end,
			execute = function() return true end,
		})
	end
end

T.test("pool_for returns nil when arbitration is switched off", function()
	-- This is what makes the consumer's `arbiter:pool_for(g) or bots.available()`
	-- fall through to exactly the v4 behaviour.
	local ALB = load()
	situation(ALB, { loose = 3, dests = 1, drills = 1 })
	ALB.arbiter:tick(0)
	T.eq(ALB.arbiter:pool_for("loot"), nil)
	T.eq(ALB.arbiter:pool_for("tasks"), nil)
end)

T.test("an enabled arbiter splits the crew between loot and pending tasks", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 1 })
	ALB.arbiter:tick(0)
	local loot = ALB.arbiter:pool_for("loot")
	local tasks = ALB.arbiter:pool_for("tasks")
	T.truthy(#loot > 0, "loot must still get bots")
	T.eq(#tasks, 1, "the single jammed drill gets exactly one bot")
	T.eq(#loot + #tasks, 4)
end)

T.test("with no pending tasks the whole crew is available for loot", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 0 })
	ALB.arbiter:tick(0)
	T.eq(#ALB.arbiter:pool_for("loot"), 4)
	T.eq(#ALB.arbiter:pool_for("tasks"), 0)
end)

T.test("with no loot the whole crew is available for tasks", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 0, dests = 1, drills = 3 })
	ALB.arbiter:tick(0)
	T.eq(#ALB.arbiter:pool_for("loot"), 0)
	T.eq(#ALB.arbiter:pool_for("tasks"), 3, "capped by the three drills")
end)

T.test("a bot that became busy since the budget was struck is dropped from its pool", function()
	-- The budget is computed once per scan but read a phase later, so a pool is
	-- re-filtered against live availability rather than trusted blindly.
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1 })
	ALB.arbiter:tick(0)
	T.eq(#ALB.arbiter:pool_for("loot"), 4)
	ALB.bots.available = function() return crew("A", "B") end
	T.eq(#ALB.arbiter:pool_for("loot"), 2, "a pool never resurrects a committed bot")
end)

T.test("the budget is published for diagnostics", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 1 })
	ALB.arbiter:tick(3)
	local fact = ALB.blackboard:get("goal_budget")
	T.truthy(fact)
	T.eq(fact.t, 3)
	T.truthy(fact.scores.loot > 0)
	T.truthy(fact.quotas.tasks >= 1)
end)

T.test("tick does nothing outside a heist", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { in_heist = false, loose = 5 })
	ALB.arbiter:tick(0)
	T.falsy(ALB.blackboard:get("goal_budget"))
	T.eq(ALB.arbiter:pool_for("loot"), nil)
end)

T.test("tick fails safe when the planner state is unavailable", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1 })
	ALB.mission_plan = { state = function() error("boom") end }
	local ok = pcall(function() ALB.arbiter:tick(0) end)
	T.truthy(ok)
	T.eq(ALB.arbiter:pool_for("loot"), nil,
		"an arbiter that cannot see the mission must abstain, not guess")
end)

T.test("on_stop clears the budget so nothing leaks between heists", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1 })
	ALB.arbiter:tick(0)
	ALB.arbiter:on_stop()
	T.eq(ALB.arbiter:pool_for("loot"), nil)
	T.falsy(ALB.blackboard:get("goal_budget"))
end)

T.test("the arbiter registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "arbiter" then found = true end
	end
	T.truthy(found)
end)

--== THE INVARIANT: disabled arbitration must be byte-for-byte v4 =============

-- Run the real coordinator over a fixed fixture and report what it assigned.
local function run_coordinator(with_arbiter, enabled)
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("planning/assignment_solver.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	if with_arbiter then mock.load("planning/arbiter.lua") end
	mock.load("managers/coordinator.lua")
	local ALB = _G.AutoLootBots
	ALB.settings.goal_arbitration = enabled and true or false

	local log = {}
	ALB.bots = { available = function() return crew("A", "B", "C", "D") end }
	ALB.tasks:register_type({
		id = "drill", enabled = true,
		candidates = function()
			return { { id = "d1", resource = "d1", cost_for = { A = 1, B = 2, C = 3, D = 4 } },
				{ id = "d2", resource = "d2", cost_for = { A = 4, B = 3, C = 2, D = 1 } } }
		end,
		cost = function(b, c) return c.cost_for[b:key()] end,
		execute = function(b, c) log[#log + 1] = b:key() .. "->" .. c.id; return true end,
	})
	if with_arbiter then
		ALB.world_model = { snapshot = function()
			return { in_heist = true, t = 0, loud = true,
				threat = { level = "safe", intensity = 0 },
				team = { allies = {}, players = {}, bots = {}, downed = {},
					available = {}, carrying = {}, bot_count = 4, downed_count = 0 },
				loot = { loose = 3, has_work = true },
				escape = { available = false, kinds = {} }, nav_ready = true, dests = 1 }
		end }
		ALB.mission_plan = { state = function()
			return { loose = 3, dests = 1, escape_available = false, downed = 0,
				bots = 4, threat = "safe", loud = true, drills_pending = 2 }
		end }
		ALB.arbiter:tick(0)
	end
	local n = ALB.coordinator:tick(0)
	table.sort(log)
	return n, table.concat(log, "|")
end

T.test("INVARIANT: a disabled arbiter changes coordinator assignment not at all", function()
	local base_n, base_log = run_coordinator(false, false)
	local off_n, off_log = run_coordinator(true, false)
	T.eq(off_n, base_n, "assignment count must match the arbiter-free build")
	T.eq(off_log, base_log, "and so must the exact bot->task pairing")
	T.truthy(base_n > 0, "the fixture must actually assign something, or this proves nothing")
end)

T.test("INVARIANT: the test above has teeth -- enabling the arbiter DOES change the pairing", function()
	-- Without this, "disabled changes nothing" could pass simply because the
	-- arbiter never affects anything at all. The fixture is built so that the two
	-- runs must differ: with the whole crew available the coordinator picks the
	-- cheapest pair (A->d1 at cost 1, D->d2 at cost 1); with the crew split, the
	-- loot goal takes A and B first, so the coordinator has to work with C and D.
	local _, off_log = run_coordinator(true, false)
	local _, on_log = run_coordinator(true, true)
	T.falsy(off_log == "", "the disabled run must actually assign something")
	T.falsy(on_log == "", "the enabled run must still assign something")
	T.falsy(off_log == on_log,
		"enabling arbitration must visibly change the assignment, or the invariant " ..
		"test proves nothing (both were: " .. off_log .. ")")
end)

--============================================================================
-- interaction work is part of the same non-loot budget
--============================================================================
-- The interaction driver executes non-loot work too. Counting only the
-- coordinator's candidates would allocate zero bots to "tasks" the moment a
-- definition migrates off the task registry -- silently undoing the arbitration
-- this layer exists for, with nothing to show it had happened.

T.test("targets held by the interaction driver count toward the task workload", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 0 })
	ALB.interaction = { discoverable = function() return 2 end }
	ALB.arbiter:tick(0)
	T.truthy(ALB.arbiter:quota("tasks") >= 1,
		"work the driver can see must still get bots allocated to it")
	T.eq(ALB.blackboard:get("goal_budget").capacities.tasks, 2)
end)

T.test("coordinator and interaction workloads are added, not chosen between", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 1 })
	ALB.interaction = { discoverable = function() return 2 end }
	ALB.arbiter:tick(0)
	T.eq(ALB.blackboard:get("goal_budget").capacities.tasks, 3)
end)

T.test("a throwing interaction driver does not abort arbitration", function()
	local ALB = load()
	ALB.settings.goal_arbitration = true
	situation(ALB, { loose = 4, dests = 1, drills = 1 })
	ALB.interaction = { discoverable = function() error("boom") end }
	local ok = pcall(function() ALB.arbiter:tick(0) end)
	T.truthy(ok)
	T.eq(ALB.blackboard:get("goal_budget").capacities.tasks, 1,
		"the coordinator's own work still counts")
end)
