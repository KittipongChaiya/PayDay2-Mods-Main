-- Auto Loot Bots :: unit tests for the HTN decomposer (v5 planning)
--
-- Behaviour trees answer "what should this bot do right now". HTN answers the
-- other question: "what does finishing this heist actually consist of, given the
-- state we are in" -- an ordered list of concrete steps, which the arbitration
-- layer then budgets bots against.
--
-- The properties that matter: order is preserved depth-first left-to-right (a
-- plan whose steps come out shuffled is not a plan), an unknown task is treated
-- as primitive rather than an error (so a module can contribute a step the
-- domain has never heard of), and decomposition is hard-bounded (a domain that
-- expands into itself must not hang the game).

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("planning/htn.lua")
	return _G.AutoLootBots
end

local function names(steps)
	local out = {}
	for i, s in ipairs(steps) do out[i] = s.task end
	return table.concat(out, ",")
end

--== primitives ==============================================================

T.test("a goal the domain does not define is itself the plan", function()
	local ALB = load()
	local steps = ALB.htn.decompose("shoot", {}, {})
	T.eq(names(steps), "shoot")
end)

T.test("an unknown subtask is emitted as an opaque primitive", function()
	-- This is what lets a module contribute a step the built-in domain has never
	-- heard of without having to register anything.
	local ALB = load()
	local domain = { run = { methods = { { subtasks = { "alpha", "beta" } } } } }
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "alpha,beta")
end)

T.test("a primitive may carry parameters through decomposition", function()
	local ALB = load()
	local domain = { run = { methods = { { subtasks = { { task = "go", where = "escape" } } } } } }
	local steps = ALB.htn.decompose("run", {}, domain)
	T.eq(steps[1].task, "go")
	T.eq(steps[1].where, "escape")
end)

--== method selection ========================================================

T.test("the first method whose condition holds is chosen", function()
	local ALB = load()
	local domain = { run = { methods = {
		{ name = "hurt", when = function(s) return s.hurt end, subtasks = { "heal" } },
		{ name = "fine", subtasks = { "work" } },
	} } }
	T.eq(names(ALB.htn.decompose("run", { hurt = true }, domain)), "heal")
	T.eq(names(ALB.htn.decompose("run", { hurt = false }, domain)), "work")
end)

T.test("a method with no condition always applies", function()
	local ALB = load()
	local domain = { run = { methods = { { subtasks = { "work" } } } } }
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "work")
end)

T.test("a task with no applicable method contributes nothing", function()
	-- Not an error: "there is nothing to do about this right now" is the normal
	-- answer for, say, securing the crew when nobody is down.
	local ALB = load()
	local domain = { run = { methods = {
		{ when = function() return false end, subtasks = { "never" } },
	} } }
	T.eq(#ALB.htn.decompose("run", {}, domain), 0)
end)

T.test("an empty method expands to nothing without failing its parent", function()
	local ALB = load()
	local domain = {
		run = { methods = { { subtasks = { "secure", "work" } } } },
		secure = { methods = { { subtasks = {} } } },
	}
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "work")
end)

T.test("a throwing condition is treated as not applicable", function()
	local ALB = load()
	local domain = { run = { methods = {
		{ when = function() error("sensor exploded") end, subtasks = { "bad" } },
		{ subtasks = { "good" } },
	} } }
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "good")
end)

T.test("the condition receives both the state and the task", function()
	local ALB = load()
	local seen_state, seen_task
	local domain = { run = { methods = { { when = function(s, task)
		seen_state, seen_task = s, task
		return true
	end, subtasks = { "x" } } } } }
	ALB.htn.decompose({ task = "run", urgency = 9 }, { mark = 1 }, domain)
	T.eq(seen_state.mark, 1)
	T.eq(seen_task.urgency, 9, "a parameterised goal must reach its own condition")
end)

--== ordering ================================================================

T.test("nested decomposition preserves depth-first left-to-right order", function()
	local ALB = load()
	local domain = {
		run = { methods = { { subtasks = { "prep", "main", "wrap" } } } },
		prep = { methods = { { subtasks = { "prep1", "prep2" } } } },
		main = { methods = { { subtasks = { "main1" } } } },
	}
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "prep1,prep2,main1,wrap")
end)

T.test("order survives three levels of nesting", function()
	local ALB = load()
	local domain = {
		a = { methods = { { subtasks = { "b", "z" } } } },
		b = { methods = { { subtasks = { "c", "y" } } } },
		c = { methods = { { subtasks = { "x" } } } },
	}
	T.eq(names(ALB.htn.decompose("a", {}, domain)), "x,y,z")
end)

--== bounds ==================================================================

T.test("a self-referential domain terminates instead of hanging", function()
	local ALB = load()
	local domain = { loop = { methods = { { subtasks = { "loop" } } } } }
	local steps, info = ALB.htn.decompose("loop", {}, domain, { max_steps = 20 })
	T.truthy(info.truncated, "the bound must be reported, not hidden")
	T.truthy(#steps <= 20)
end)

T.test("a domain that fans out without end is bounded too", function()
	local ALB = load()
	local domain = { grow = { methods = { { subtasks = { "grow", "grow" } } } } }
	local steps, info = ALB.htn.decompose("grow", {}, domain, { max_steps = 30 })
	T.truthy(info.truncated)
	T.truthy(#steps <= 30)
end)

T.test("a normal plan is not reported as truncated", function()
	local ALB = load()
	local domain = { run = { methods = { { subtasks = { "a", "b" } } } } }
	local _, info = ALB.htn.decompose("run", {}, domain)
	T.falsy(info.truncated)
	T.eq(info.expansions, 1, "one compound task was expanded")
end)

--== defensive inputs ========================================================

T.test("a nil goal yields an empty plan rather than an error", function()
	local ALB = load()
	T.eq(#ALB.htn.decompose(nil, {}, {}), 0)
end)

T.test("a nil domain treats the goal as primitive", function()
	local ALB = load()
	T.eq(names(ALB.htn.decompose("shoot", {}, nil)), "shoot")
end)

T.test("a malformed method is skipped rather than crashing the plan", function()
	local ALB = load()
	local domain = { run = { methods = {
		{ subtasks = "not a list" },
		{ subtasks = { "good" } },
	} } }
	T.eq(names(ALB.htn.decompose("run", {}, domain)), "good")
end)

--== helpers =================================================================

T.test("names renders a plan as a readable one-liner", function()
	local ALB = load()
	local domain = { run = { methods = { { subtasks = { "a", "b" } } } } }
	T.eq(ALB.htn.names(ALB.htn.decompose("run", {}, domain)), "a > b")
end)

T.test("contains reports whether a step is in the plan", function()
	local ALB = load()
	local steps = ALB.htn.decompose("run", {},
		{ run = { methods = { { subtasks = { "a", "b" } } } } })
	T.truthy(ALB.htn.contains(steps, "b"))
	T.falsy(ALB.htn.contains(steps, "c"))
end)
