-- Auto Loot Bots :: unit tests for the task-instance lifecycle (v4)
--
-- The generalised execution layer over ALB.tasks: start() claims a candidate's
-- resource, runs its type's execute (passing the live instance so callbacks can
-- report done/failed), and tracks it; reconcile() ends finished/invalid/timed-out
-- instances and releases their claim. Drill/ECM/interaction/deploy task types all
-- ride on this instead of each re-implementing a mini state machine.
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	return _G.AutoLootBots
end

local function bot(k) return { key = function() return k end } end

-- A bot carrying a live objective, with a brain that records set_objective.
local function bot_with_obj(k, initial_obj)
	local brain = { _obj = initial_obj }
	function brain:objective() return self._obj end
	function brain:set_objective(o) self._obj = o end
	return {
		_alive = true,
		key = function() return k end,
		brain = function() return brain end,
	}
end

-- A task type whose execute records the instance it was given and honours the
-- candidate's optional is_done/is_valid predicates.
local function make_type(id, overrides)
	overrides = overrides or {}
	local d = {
		id = id,
		candidates = function() return {} end,
		cost = function() return 0 end,
		execute = function(_b, cand, inst)
			cand._inst = inst
			return cand.exec_ok ~= false
		end,
	}
	for k, v in pairs(overrides) do d[k] = v end
	return d
end

T.test("start claims the resource, runs execute, and tracks an active instance", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	local inst = ALB.tasks:start(bot("A"), cand, 0)
	T.truthy(inst)
	T.eq(ALB.blackboard:owner_of("r1"), "A")
	T.eq(ALB.tasks:active_count(), 1)
	T.eq(inst.phase, "active")
end)

T.test("start refuses a resource already claimed by another owner (no execute)", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	ALB.blackboard:claim("r1", "other")
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	T.eq(ALB.tasks:start(bot("A"), cand, 0), nil)
	T.eq(cand._inst, nil)                 -- execute never ran
	T.eq(ALB.blackboard:owner_of("r1"), "other")
end)

T.test("start releases the claim and returns nil when execute fails", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", resource = "r1", exec_ok = false, _type = ALB.tasks:get("drill") }
	T.eq(ALB.tasks:start(bot("A"), cand, 0), nil)
	T.falsy(ALB.blackboard:is_claimed("r1"))
	T.eq(ALB.tasks:active_count(), 0)
end)

T.test("start passes the live instance to execute so callbacks can report status", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	local inst = ALB.tasks:start(bot("A"), cand, 0)
	T.eq(cand._inst, inst)                -- execute received the instance
end)

T.test("a resource-less candidate is one-shot: executes, tracks nothing", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", _type = ALB.tasks:get("drill") }  -- no resource
	T.truthy(ALB.tasks:start(bot("A"), cand, 0))
	T.eq(ALB.tasks:active_count(), 0)
end)

T.test("reconcile ends an instance its callback marked done and releases the claim", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	local inst = ALB.tasks:start(bot("A"), cand, 0)
	inst.phase = "done"                   -- as a complete_clbk would set
	ALB.tasks:reconcile(1, {})
	T.eq(ALB.tasks:active_count(), 0)
	T.falsy(ALB.blackboard:is_claimed("r1"))
end)

T.test("reconcile ends an instance when the type's is_done predicate is true", function()
	local ALB = load()
	local fixed = false
	ALB.tasks:register_type(make_type("drill", { is_done = function() return fixed end }))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	ALB.tasks:start(bot("A"), cand, 0)
	ALB.tasks:reconcile(1, {})
	T.eq(ALB.tasks:active_count(), 1)     -- not done yet
	fixed = true
	ALB.tasks:reconcile(2, {})
	T.eq(ALB.tasks:active_count(), 0)
	T.falsy(ALB.blackboard:is_claimed("r1"))
end)

T.test("reconcile ends an invalid instance (bot gone) and calls on_end", function()
	local ALB = load()
	local ended = nil
	ALB.tasks:register_type(make_type("drill", {
		is_valid = function() return false end,
		on_end = function(_inst, reason) ended = reason end,
	}))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	ALB.tasks:start(bot("A"), cand, 0)
	ALB.tasks:reconcile(1, {})
	T.eq(ALB.tasks:active_count(), 0)
	T.eq(ended, "invalid")
	T.falsy(ALB.blackboard:is_claimed("r1"))
end)

T.test("reconcile abandons an instance that exceeds the task timeout", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	ALB.tasks:start(bot("A"), cand, 0)
	ALB.tasks:reconcile(ALB.C.task_timeout + 1, {})
	T.eq(ALB.tasks:active_count(), 0)
	T.falsy(ALB.blackboard:is_claimed("r1"))
end)

T.test("reconcile revokes a stranded task objective so the bot rejoins the pool", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill", { timeout = 5 }))
	local b = bot_with_obj("A", { alb_task = "drill" })  -- bot still on its task objective
	local cand = { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }
	ALB.tasks:start(b, cand, 0)
	ALB.tasks:reconcile(100, {})                          -- past the 5s timeout
	T.eq(b:brain():objective(), nil)                     -- objective cleared (not stranded)
	T.falsy(ALB.blackboard:is_claimed("r1"))
end)

T.test("reconcile does not touch a non-task objective on a bot", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill", { timeout = 5 }))
	local other = { alb_job = true }                      -- a loot objective, not ours to clear
	local b = bot_with_obj("A", other)
	ALB.tasks:start(b, { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }, 0)
	ALB.tasks:reconcile(100, {})
	T.eq(b:brain():objective(), other)                   -- left alone
end)

T.test("reset_active drops all instances without touching the type registry", function()
	local ALB = load()
	ALB.tasks:register_type(make_type("drill"))
	ALB.tasks:start(bot("A"), { type = "drill", resource = "r1", _type = ALB.tasks:get("drill") }, 0)
	ALB.tasks:reset_active()
	T.eq(ALB.tasks:active_count(), 0)
	T.eq(ALB.tasks:count(), 1)
end)
