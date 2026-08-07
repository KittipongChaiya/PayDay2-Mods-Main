-- Auto Loot Bots :: unit tests for the mission coordinator (v4)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local exec_log

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua")
	mock.load("core/blackboard.lua")
	mock.load("planning/assignment_solver.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	mock.load("managers/coordinator.lua")
	exec_log = {}
	return _G.AutoLootBots
end

local function bot(k) return { key = function() return k end } end

-- cands: list of candidate tables; each may carry .resource, .exec_ok, and a
-- per-bot cost map .cost_for = { [botkey] = number }.
local function make_type(id, cands)
	return {
		id = id,
		candidates = function() return cands end,
		cost = function(b, c)
			if c.cost_for then return c.cost_for[b:key()] end
			return c.c or 0
		end,
		can_assign = function(b, c)
			if c.assign_only then return c.assign_only[b:key()] == true end
			return true
		end,
		execute = function(b, c)
			exec_log[#exec_log + 1] = { bot = b:key(), cand = c.id }
			return c.exec_ok ~= false
		end,
	}
end

T.test("inert: with no task types registered, tick() does nothing and returns 0", function()
	local ALB = load()
	ALB.bots = { available = function() return { bot("A"), bot("B") } end }
	T.eq(ALB.coordinator:tick(0), 0)
	T.eq(#exec_log, 0)
end)

T.test("plan: solves the globally optimal bot x candidate matching, best-first", function()
	local ALB = load()
	local c1 = { id = "c1", cost_for = { A = 1, B = 9 } }
	local c2 = { id = "c2", cost_for = { A = 9, B = 1 } }
	ALB.tasks:register_type(make_type("drill", { c1, c2 }))
	local cands = ALB.tasks:candidates({})
	local A, B = bot("A"), bot("B")
	local plan = ALB.coordinator.plan({ A, B }, cands, {})
	T.eq(#plan, 2)
	local got = {}
	for _, m in ipairs(plan) do got[m.bot:key()] = m.cand.id end
	T.eq(got.A, "c1")
	T.eq(got.B, "c2")
end)

T.test("plan: a pair the bot can't take is excluded from the matching", function()
	local ALB = load()
	local c1 = { id = "c1", c = 1, assign_only = { B = true } }
	ALB.tasks:register_type(make_type("drill", { c1 }))
	local cands = ALB.tasks:candidates({})
	local plan = ALB.coordinator.plan({ bot("A"), bot("B") }, cands, {})
	T.eq(#plan, 1)
	T.eq(plan[1].bot:key(), "B")
end)

T.test("tick: executes best assignments, claims their resources, honours the per-tick cap", function()
	local ALB = load()
	-- identity-optimal 3x3, but max_assign_per_tick caps at 2
	local cs = {
		{ id = "c1", resource = "r1", cost_for = { A = 1, B = 9, C = 9 } },
		{ id = "c2", resource = "r2", cost_for = { A = 9, B = 1, C = 9 } },
		{ id = "c3", resource = "r3", cost_for = { A = 9, B = 9, C = 1 } },
	}
	ALB.tasks:register_type(make_type("drill", cs))
	ALB.bots = { available = function() return { bot("A"), bot("B"), bot("C") } end }
	T.eq(ALB.C.max_assign_per_tick, 2)
	local n = ALB.coordinator:tick(0)
	T.eq(n, 2)
	T.eq(#exec_log, 2)
	-- exactly the two executed resources are claimed
	local claimed = 0
	for _, r in ipairs({ "r1", "r2", "r3" }) do
		if ALB.blackboard:is_claimed(r) then claimed = claimed + 1 end
	end
	T.eq(claimed, 2)
end)

T.test("tick: a resource already claimed by another owner is skipped (no double work)", function()
	local ALB = load()
	ALB.blackboard:claim("r1", "someone_else")
	ALB.tasks:register_type(make_type("drill", { { id = "c1", resource = "r1", c = 1 } }))
	ALB.bots = { available = function() return { bot("A") } end }
	T.eq(ALB.coordinator:tick(0), 0)
	T.eq(#exec_log, 0)
	T.eq(ALB.blackboard:owner_of("r1"), "someone_else")
end)

T.test("tick: a failed execute releases the claim so the resource can be retried", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill", { { id = "c1", resource = "r1", c = 1, exec_ok = false } }))
	ALB.bots = { available = function() return { bot("A") } end }
	T.eq(ALB.coordinator:tick(0), 0)
	T.eq(#exec_log, 1)                        -- it tried
	T.falsy(ALB.blackboard:is_claimed("r1"))  -- but released on failure
end)
