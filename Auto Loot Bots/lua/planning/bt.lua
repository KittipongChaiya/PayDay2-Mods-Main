-- Auto Loot Bots :: behaviour trees (v5 planning)
--
-- The v3/v4 behaviour manager picks ONE role per bot by comparing flat utility
-- scores. That is the right shape for "which job should this idle bot take", and
-- it stays exactly as it is. What it cannot express is structure INSIDE a role:
-- "retreat if the danger is lethal, otherwise regroup if isolated, otherwise
-- reposition out of the crossfire, otherwise hold" is a priority cascade with
-- conditions and fallbacks, and writing that as a utility number per option
-- means inventing scores whose only job is to reproduce an ordering.
--
-- This is that missing shape: a small, pure behaviour-tree library.
--
-- THREE DESIGN COMMITMENTS
--
--  1. A TREE IS DATA. Nodes hold no per-run state, so one tree definition is
--     shared by every bot. Anything stateful (cooldowns, the trace) lives in the
--     caller's context table. Had cooldowns lived on the node, one bot firing
--     would put the whole crew on cooldown -- the kind of bug that looks like the
--     AI "randomly stopping" and is near-impossible to reproduce.
--
--  2. REACTIVE, NOT RESUMING. Sequences and selectors re-evaluate from their
--     first child on every run rather than resuming where they left off. Classic
--     "memory" nodes are more efficient, but they let a bot keep executing a
--     branch whose precondition stopped being true -- for a combat tree, that is
--     a bot holding a retreat it no longer needs. Correctness over cycles: these
--     trees run a few times a second over a handful of nodes.
--
--  3. A FAILING LEAF IS A FAILED BRANCH, NOT A FAILED SCAN. Every leaf is
--     pcall-guarded and a throw reads as FAILURE, so a broken sensor costs one
--     branch and the selector below it still gets its turn.
--
-- The optional `trace` argument records the path actually taken, which is what
-- the v5 diagnostics dump renders as a tree view -- "why did the bot do that" is
-- otherwise unanswerable after the fact.
--
-- FIRST CONSUMER: the tactical combat behaviour in V5.7. It is built here, ahead
-- of that, because the arbitration layer in V5.3 reads the same status vocabulary
-- and both are easier to review as one pure, fully-tested primitive.
--
-- Pure Lua: no engine access at all.

local ALB = _G.AutoLootBots

ALB.bt = ALB.bt or {}
local BT = ALB.bt

-- Distinct string constants rather than numbers: they show up directly in the
-- trace and in log lines, and a mistyped comparison fails loudly instead of
-- silently matching a neighbouring integer.
BT.SUCCESS = "success"
BT.FAILURE = "failure"
BT.RUNNING = "running"

-- Every node gets an identity at construction, used to key its per-context state.
-- A monotonic counter (not the name) so two nodes may share a readable name
-- without sharing a cooldown.
BT._next_id = BT._next_id or 0
local function next_id()
	BT._next_id = BT._next_id + 1
	return BT._next_id
end

--============================================================================
-- leaves
--============================================================================

-- Normalise what a user function returned into a status. A boolean is the common
-- case and is accepted directly; anything unrecognised (including nil) is
-- FAILURE, so a function that forgot to return cannot read as success.
local function as_status(v)
	if v == BT.SUCCESS or v == BT.FAILURE or v == BT.RUNNING then return v end
	if v == true then return BT.SUCCESS end
	return BT.FAILURE
end

-- A leaf that does something. `fn(ctx)` returns a status, or a boolean.
function BT.action(name, fn)
	return { id = next_id(), kind = "action", name = name, fn = fn }
end

-- A leaf that tests something. `fn(ctx)` returns truthy for SUCCESS.
-- Semantically identical to an action returning a boolean; kept separate because
-- a tree reads far better when its guards are visibly guards.
function BT.condition(name, fn)
	return { id = next_id(), kind = "condition", name = name, fn = fn }
end

--============================================================================
-- composites
--============================================================================

-- AND: run children in order until one does not succeed. An empty sequence
-- succeeds (nothing was asked for, nothing failed).
function BT.sequence(name, children)
	return { id = next_id(), kind = "sequence", name = name, children = children or {} }
end

-- OR: run children in order until one does not fail. An empty selector fails
-- (no alternative worked, because there were none).
function BT.selector(name, children)
	return { id = next_id(), kind = "selector", name = name, children = children or {} }
end

--============================================================================
-- decorators
--============================================================================

-- Swap SUCCESS and FAILURE. RUNNING passes through untouched -- an unfinished
-- action has not produced a result to invert.
function BT.inverter(name, child)
	return { id = next_id(), kind = "inverter", name = name, child = child }
end

-- Force SUCCESS, so an optional step cannot break the sequence containing it.
function BT.succeeder(name, child)
	return { id = next_id(), kind = "succeeder", name = name, child = child }
end

-- Refuse to run the child again within `seconds` of it last COMPLETING. A child
-- that returned RUNNING has not completed, so it is not put on cooldown -- the
-- alternative would cut an action off midway.
--
-- Reads the clock from `ctx.now`, so the tree stays free of engine access and a
-- test can drive time directly.
function BT.cooldown(name, child, seconds)
	return { id = next_id(), kind = "cooldown", name = name, child = child,
		seconds = seconds or 0 }
end

--============================================================================
-- execution
--============================================================================

-- Per-context node state, created lazily. Lives on the CONTEXT (see commitment 1),
-- so the same tree run against two bots keeps two sets of cooldowns.
local function state_of(ctx, node)
	local all = ctx._bt_state
	if not all then
		all = {}
		ctx._bt_state = all
	end
	local s = all[node.id]
	if not s then
		s = {}
		all[node.id] = s
	end
	return s
end

local function record(trace, node, status, depth)
	if not trace then return end
	trace[#trace + 1] = { name = node.name, kind = node.kind, status = status, depth = depth }
end

local run_node

-- Leaves are the only place user code is called, so they are the only place that
-- needs guarding. A throw is reported once at DEBUG and read as FAILURE.
local function run_leaf(node, ctx)
	local ok, res = pcall(node.fn, ctx)
	if not ok then
		ALB.logger:debug(ALB.logger.SUB.behavior, nil,
			"bt leaf '%s' failed: %s", tostring(node.name), tostring(res))
		return BT.FAILURE
	end
	return as_status(res)
end

local function run_sequence(node, ctx, trace, depth)
	for i = 1, #node.children do
		local status = run_node(node.children[i], ctx, trace, depth + 1)
		if status ~= BT.SUCCESS then return status end
	end
	return BT.SUCCESS
end

local function run_selector(node, ctx, trace, depth)
	for i = 1, #node.children do
		local status = run_node(node.children[i], ctx, trace, depth + 1)
		if status ~= BT.FAILURE then return status end
	end
	return BT.FAILURE
end

local function run_cooldown(node, ctx, trace, depth)
	local s = state_of(ctx, node)
	local now = ctx.now or 0
	if s.until_t and now < s.until_t then return BT.FAILURE end
	local status = run_node(node.child, ctx, trace, depth + 1)
	if status ~= BT.RUNNING then s.until_t = now + node.seconds end
	return status
end

-- Dispatch. The trace entry for a composite is written BEFORE its children run,
-- so the recorded order reads top-down like the tree itself; its status is
-- patched in once known.
run_node = function(node, ctx, trace, depth)
	depth = depth or 0
	if not node then return BT.FAILURE end

	local kind = node.kind
	if kind == "action" or kind == "condition" then
		local status = run_leaf(node, ctx)
		record(trace, node, status, depth)
		return status
	end

	local slot
	if trace then
		record(trace, node, BT.RUNNING, depth)
		slot = #trace
	end

	local status
	if kind == "sequence" then
		status = run_sequence(node, ctx, trace, depth)
	elseif kind == "selector" then
		status = run_selector(node, ctx, trace, depth)
	elseif kind == "inverter" then
		local child = run_node(node.child, ctx, trace, depth + 1)
		if child == BT.SUCCESS then status = BT.FAILURE
		elseif child == BT.FAILURE then status = BT.SUCCESS
		else status = child end
	elseif kind == "succeeder" then
		local child = run_node(node.child, ctx, trace, depth + 1)
		status = (child == BT.RUNNING) and BT.RUNNING or BT.SUCCESS
	elseif kind == "cooldown" then
		status = run_cooldown(node, ctx, trace, depth)
	else
		status = BT.FAILURE
	end

	if slot then trace[slot].status = status end
	return status
end

-- Run `tree` against `ctx`. Pass `trace` (a fresh table) to record the path
-- taken; omit it and no trace work is done at all.
function BT.run(tree, ctx, trace)
	return run_node(tree, ctx or {}, trace, 0)
end

-- Render a trace as indented text for the diagnostics dump. Statuses are spelled
-- out because the reader is a person trying to understand a decision.
function BT.describe(trace)
	local lines = {}
	for _, e in ipairs(trace or {}) do
		lines[#lines + 1] = string.rep("  ", e.depth) .. tostring(e.name) ..
			" [" .. tostring(e.kind) .. "] -> " .. string.upper(tostring(e.status))
	end
	return table.concat(lines, "\n")
end

-- Drop any tree state a context accumulated (cooldowns). Used when a bot's role
-- changes and its history should not carry over.
function BT.reset(ctx)
	if ctx then ctx._bt_state = nil end
end

return BT
