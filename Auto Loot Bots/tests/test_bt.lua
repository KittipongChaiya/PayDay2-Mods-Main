-- Auto Loot Bots :: unit tests for the behaviour-tree library (v5 planning)
--
-- Two properties carry most of the weight here. First, a tree is DATA: one
-- definition is shared by every bot, and per-run state (cooldowns, the node
-- trace) lives in the caller's context, so two bots running the same tree cannot
-- interfere. Second, a leaf that throws must read as FAILURE, never propagate --
-- one bad sensor should cost a branch, not the scan.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("planning/bt.lua")
	return _G.AutoLootBots
end

-- A leaf returning a fixed status, counting how often it ran.
local function leaf(BT, name, status, log)
	return BT.action(name, function()
		if log then log[#log + 1] = name end
		return status
	end)
end

--== statuses ================================================================

T.test("the three statuses are distinct values", function()
	local ALB = load()
	local BT = ALB.bt
	T.falsy(BT.SUCCESS == BT.FAILURE)
	T.falsy(BT.SUCCESS == BT.RUNNING)
	T.falsy(BT.FAILURE == BT.RUNNING)
end)

T.test("an action may return a boolean instead of a status", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.action("y", function() return true end), {}), BT.SUCCESS)
	T.eq(BT.run(BT.action("n", function() return false end), {}), BT.FAILURE)
	T.eq(BT.run(BT.action("nil", function() return nil end), {}), BT.FAILURE)
end)

T.test("a condition maps truthiness to success or failure", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.condition("hot", function(ctx) return ctx.hot end), { hot = true }), BT.SUCCESS)
	T.eq(BT.run(BT.condition("hot", function(ctx) return ctx.hot end), { hot = false }), BT.FAILURE)
end)

T.test("an action receives the context", function()
	local ALB = load()
	local BT = ALB.bt
	local seen
	BT.run(BT.action("a", function(ctx) seen = ctx.marker; return true end), { marker = 42 })
	T.eq(seen, 42)
end)

--== sequence ================================================================

T.test("a sequence succeeds only when every child succeeds", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.sequence("s", {
		leaf(BT, "a", BT.SUCCESS, log), leaf(BT, "b", BT.SUCCESS, log),
	})
	T.eq(BT.run(node, {}), BT.SUCCESS)
	T.eq(#log, 2)
end)

T.test("a sequence stops at the first failure", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.sequence("s", {
		leaf(BT, "a", BT.SUCCESS, log),
		leaf(BT, "b", BT.FAILURE, log),
		leaf(BT, "c", BT.SUCCESS, log),
	})
	T.eq(BT.run(node, {}), BT.FAILURE)
	T.eq(#log, 2, "the child after the failure must not run")
end)

T.test("a sequence reports RUNNING and does not go past the running child", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.sequence("s", {
		leaf(BT, "a", BT.SUCCESS, log),
		leaf(BT, "b", BT.RUNNING, log),
		leaf(BT, "c", BT.SUCCESS, log),
	})
	T.eq(BT.run(node, {}), BT.RUNNING)
	T.eq(#log, 2)
end)

T.test("an empty sequence succeeds", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.sequence("s", {}), {}), BT.SUCCESS)
end)

--== selector ================================================================

T.test("a selector takes the first child that succeeds", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.selector("s", {
		leaf(BT, "a", BT.FAILURE, log),
		leaf(BT, "b", BT.SUCCESS, log),
		leaf(BT, "c", BT.SUCCESS, log),
	})
	T.eq(BT.run(node, {}), BT.SUCCESS)
	T.eq(#log, 2, "later alternatives must not be tried once one works")
end)

T.test("a selector fails only when every child fails", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.selector("s", { leaf(BT, "a", BT.FAILURE), leaf(BT, "b", BT.FAILURE) })
	T.eq(BT.run(node, {}), BT.FAILURE)
end)

T.test("a selector propagates RUNNING", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.selector("s", {
		leaf(BT, "a", BT.FAILURE, log),
		leaf(BT, "b", BT.RUNNING, log),
		leaf(BT, "c", BT.SUCCESS, log),
	})
	T.eq(BT.run(node, {}), BT.RUNNING)
	T.eq(#log, 2)
end)

T.test("an empty selector fails", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.selector("s", {}), {}), BT.FAILURE)
end)

--== decorators ==============================================================

T.test("an inverter swaps success and failure but leaves RUNNING alone", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.inverter("i", leaf(BT, "a", BT.SUCCESS)), {}), BT.FAILURE)
	T.eq(BT.run(BT.inverter("i", leaf(BT, "a", BT.FAILURE)), {}), BT.SUCCESS)
	T.eq(BT.run(BT.inverter("i", leaf(BT, "a", BT.RUNNING)), {}), BT.RUNNING)
end)

T.test("a succeeder turns failure into success, so a sequence can continue past it", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.succeeder("s", leaf(BT, "a", BT.FAILURE)), {}), BT.SUCCESS)
	T.eq(BT.run(BT.succeeder("s", leaf(BT, "a", BT.RUNNING)), {}), BT.RUNNING)
end)

--== the guard ===============================================================

T.test("a throwing leaf reads as failure rather than propagating", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.action("boom", function() error("sensor exploded") end)
	local ok, status = pcall(function() return BT.run(node, {}) end)
	T.truthy(ok, "the error must not escape the tree")
	T.eq(status, BT.FAILURE)
end)

T.test("a throwing child costs its branch, not the whole tree", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.selector("s", {
		BT.action("boom", function() error("nope") end),
		leaf(BT, "fallback", BT.SUCCESS),
	})
	T.eq(BT.run(node, {}), BT.SUCCESS, "the fallback branch must still be reached")
end)

T.test("a throwing condition reads as false", function()
	local ALB = load()
	local BT = ALB.bt
	T.eq(BT.run(BT.condition("c", function() error("nope") end), {}), BT.FAILURE)
end)

--== reactivity ==============================================================

T.test("a tree re-evaluates from the top every run", function()
	-- Stateless (reactive) sequences: conditions are re-checked each tick, which
	-- is what a combat tree needs -- "retreat if the danger is lethal" must stop
	-- applying the moment it is not.
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.sequence("s", {
		BT.condition("still-hot", function(ctx) return ctx.hot end),
		leaf(BT, "act", BT.RUNNING, log),
	})
	local ctx = { hot = true }
	T.eq(BT.run(node, ctx), BT.RUNNING)
	ctx.hot = false
	T.eq(BT.run(node, ctx), BT.FAILURE, "the condition must be re-checked, not remembered")
	T.eq(#log, 1)
end)

--== cooldown ================================================================

T.test("a cooldown blocks its child until the interval elapses", function()
	local ALB = load()
	local BT = ALB.bt
	local log = {}
	local node = BT.cooldown("cd", leaf(BT, "a", BT.SUCCESS, log), 5)
	local ctx = { now = 0 }
	T.eq(BT.run(node, ctx), BT.SUCCESS)
	ctx.now = 2
	T.eq(BT.run(node, ctx), BT.FAILURE, "still cooling down")
	T.eq(#log, 1)
	ctx.now = 6
	T.eq(BT.run(node, ctx), BT.SUCCESS)
	T.eq(#log, 2)
end)

T.test("cooldown state lives in the context, so one tree serves many bots", function()
	-- The critical property: the tree is shared data. If cooldown state lived on
	-- the node, one bot firing would put every other bot on cooldown too.
	local ALB = load()
	local BT = ALB.bt
	local node = BT.cooldown("cd", leaf(BT, "a", BT.SUCCESS), 5)
	local bot_a, bot_b = { now = 0 }, { now = 0 }
	T.eq(BT.run(node, bot_a), BT.SUCCESS)
	T.eq(BT.run(node, bot_a), BT.FAILURE)
	T.eq(BT.run(node, bot_b), BT.SUCCESS, "a second bot must not inherit the first's cooldown")
end)

T.test("a running child does not start its cooldown", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.cooldown("cd", leaf(BT, "a", BT.RUNNING), 5)
	local ctx = { now = 0 }
	T.eq(BT.run(node, ctx), BT.RUNNING)
	T.eq(BT.run(node, ctx), BT.RUNNING, "an unfinished action is not a completed one")
end)

--== the trace (feeds the v5 debugger) =======================================

T.test("run records a trace of the nodes it visited", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.sequence("root", {
		BT.condition("hot", function() return true end),
		BT.action("retreat", function() return true end),
	})
	local trace = {}
	BT.run(node, {}, trace)
	T.eq(#trace, 3, "the root and both children")
	T.eq(trace[1].name, "root")
	T.eq(trace[1].depth, 0)
	T.eq(trace[2].name, "hot")
	T.eq(trace[2].depth, 1)
	T.eq(trace[3].name, "retreat")
	T.eq(trace[3].status, BT.SUCCESS)
end)

T.test("the trace records only the branch actually taken", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.selector("root", {
		BT.action("first", function() return true end),
		BT.action("never", function() return true end),
	})
	local trace = {}
	BT.run(node, {}, trace)
	T.eq(#trace, 2)
	for _, entry in ipairs(trace) do
		T.falsy(entry.name == "never", "an untried branch must not appear in the trace")
	end
end)

T.test("tracing is optional and costs nothing when omitted", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.sequence("root", { BT.action("a", function() return true end) })
	T.eq(BT.run(node, {}), BT.SUCCESS)   -- no trace argument at all
end)

T.test("describe renders a trace as readable lines for the debug dump", function()
	local ALB = load()
	local BT = ALB.bt
	local node = BT.sequence("root", { BT.action("a", function() return true end) })
	local trace = {}
	BT.run(node, {}, trace)
	local text = BT.describe(trace)
	T.truthy(text:find("root"), "the dump must name the root")
	T.truthy(text:find("a"), "and the leaf")
	T.truthy(text:find("SUCCESS"), "and the outcome in words, not a number")
end)

--== composition =============================================================

T.test("a realistic nested tree picks the branch its context calls for", function()
	local ALB = load()
	local BT = ALB.bt
	-- retreat if lethal > regroup if isolated > hold
	local tree = BT.selector("combat", {
		BT.sequence("retreat", {
			BT.condition("lethal", function(c) return c.danger >= 3 end),
			BT.action("run-away", function() return true end),
		}),
		BT.sequence("regroup", {
			BT.condition("isolated", function(c) return c.alone end),
			BT.action("close-up", function() return true end),
		}),
		BT.action("hold", function() return true end),
	})

	local function chosen(ctx)
		local trace = {}
		BT.run(tree, ctx, trace)
		return trace[#trace].name
	end
	T.eq(chosen({ danger = 5, alone = false }), "run-away")
	T.eq(chosen({ danger = 0, alone = true }), "close-up")
	T.eq(chosen({ danger = 0, alone = false }), "hold")
end)
