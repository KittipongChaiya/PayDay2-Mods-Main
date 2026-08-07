-- Auto Loot Bots :: goal arbitration (v5 planning)
--
-- THE PROBLEM THIS EXISTS FOR
--
-- v4 has two independent schedulers drawing from one pool of bots. The loot
-- scheduler runs in the controller's schedule phase; the mission coordinator runs
-- later, in the manager pass. Whoever runs first wins, because a bot that just
-- took a loot job carries an `alb_job` objective and `bots.available()` stops
-- offering it. That ordering was never a decision -- it is an accident of where
-- the two phases sit -- and its consequence is that while there is loot on the
-- floor, a jammed drill can go unattended indefinitely. A bag is incremental; a
-- jammed drill halts the heist. The current behaviour has that backwards.
--
-- This layer sits ABOVE both schedulers and decides how many bots each goal gets
-- before either of them runs. Neither scheduler's internals change: they keep
-- their own optimal matching, their own costs, their own execution. The only
-- thing that changes is where they source their pool -- one line each.
--
-- WHAT IT DOES NOT DO. It allocates HOW MANY bots a goal gets, not WHICH ones.
-- Within a pool, each scheduler still solves its own assignment optimally, which
-- is where the real matching quality lives. The partition itself is deterministic
-- by sorted key rather than position-aware, so the arbiter can hand the loot pool
-- a bot that happened to be standing next to the drill. That is a real (small)
-- quality loss against v4, which always gave loot first pick of everyone, and it
-- is the reason this phase ships OFF by default with an in-game gate: whether it
-- matters in practice is a question for a real heist, not for a unit test.
--
-- ONE GOAL PER CONSUMER, AND NO MORE. Only goals that something actually consumes
-- are scored: "loot" (the loot scheduler) and "tasks" (the coordinator: drills,
-- ECM, and any future interaction). "defend" is deliberately absent until V5.7
-- gives it a consumer -- allocating bots to a goal nobody reads would silently
-- remove them from loot and hand them to nobody, which is a regression wearing a
-- feature's clothes.
--
-- IT NEVER PRE-EMPTS A CARRIER. The arbiter divides the FREE pool -- the bots
-- `bots.available()` already offers. A bot mid-haul is not in that pool and is
-- never reassigned, which means that with the whole crew carrying, a drill that
-- jams still waits for someone to finish. Pre-empting would mean making a bot
-- drop a bag, possibly somewhere awkward, to go and press a button: a much larger
-- behaviour change than this layer is meant to be, and against the assist-tuned
-- posture the mod has held since v4. Revive already pre-empts loot through
-- priorities.lua, which is the one case worth interrupting a haul for. If in-game
-- testing shows objectives still starving behind a fully-committed crew, that is
-- a redistribution problem for the teamwork layer, not a scoring problem here.
--
-- TIMING. This is a manager, so it runs in the registry pass after the world
-- model and the mission planner and before the coordinator. The coordinator
-- therefore reads a budget struck this scan; the loot scheduler, which runs in an
-- earlier phase, reads the previous scan's (0.4s by default). That lag is
-- acceptable for a decision about how to divide a crew, and it is the reason
-- pool_for() re-filters against live availability rather than trusting the
-- remembered roster.
--
-- DEFAULT OFF. With `goal_arbitration` false, pool_for() returns nil, every
-- consumer falls through to `bots.available()`, and the mod behaves exactly as
-- 4.1.0 did -- asserted by the INVARIANT tests in tests/test_arbiter.lua.

local ALB = _G.AutoLootBots

ALB.arbiter = ALB.arbiter or (ALB.Manager and ALB.Manager.new("arbiter"))
	or { name = "arbiter", enabled = true }
local AR = ALB.arbiter

-- The goals that currently have a consumer. Adding one is a line here plus the
-- scoring branch below -- and, crucially, a consumer that actually reads it.
AR.GOALS = { "loot", "tasks" }

AR._quotas = AR._quotas or nil    -- nil = no budget struck (disabled/abstaining)
AR._pools = AR._pools or {}       -- goal -> ordered list of bot KEYS
AR._scores = AR._scores or {}

--============================================================================
-- scoring (pure)
--============================================================================

-- Utility of pursuing `goal` in `state`. Zero means "do not allocate to this at
-- all", which is different from "allocate a little": a goal with no work must
-- score zero so the allocator skips it entirely.
--
-- The weights encode one judgement worth stating: a blocked objective outranks
-- incremental loot. `task_base` (14) sits above `loot_base` (10) so a single
-- jammed drill outbids a couple of loose bags, while a floor covered in loot
-- still wins the majority of the crew.
function AR.score_goal(goal, state, opts)
	opts = opts or {}
	state = state or {}

	if goal == "loot" then
		local loose = state.loose or 0
		if loose <= 0 then return 0 end
		local v = (opts.loot_base or 10)
		-- Capped: forty bags is not four times as urgent as ten, and without this
		-- the loot goal would win every arbitration on a bank map forever.
		v = v + math.min(loose, opts.loot_bag_cap or 5) * (opts.loot_per_bag or 2)
		if state.escape_available then v = v + (opts.loot_escape_bonus or 8) end
		if (state.dests or 0) <= 0 then
			-- Nowhere to secure bags yet, so this is staging: worth doing, worth
			-- less than delivering.
			v = v * (opts.loot_staging_factor or 0.5)
		end
		if state.threat == "high" then
			-- Hauling through a firefight loses bags and bots.
			v = v * (opts.loot_danger_factor or 0.6)
		end
		return v
	end

	if goal == "tasks" then
		local work = state.task_work or 0
		if work <= 0 then return 0 end
		return (opts.task_base or 14) + work * (opts.task_per_item or 6)
	end

	return 0
end

--============================================================================
-- allocation (pure)
--============================================================================

-- Divide `n` bots between goals by score, respecting each goal's capacity.
--
-- Two properties are deliberate:
--
--  * ANTI-STARVATION. Every eligible goal receives one bot before any goal
--    receives a second. That is the entire point of the layer -- without it, a
--    high-scoring loot goal takes the crew and the drill waits, which is exactly
--    the v4 behaviour being fixed.
--
--  * DIMINISHING RETURNS. Spare bots then go to whichever goal has the highest
--    score-per-bot-already-assigned, so a goal worth twice as much gets roughly
--    twice the crew rather than all of it.
--
-- Deterministic throughout: goals are processed in a sorted, score-ranked order,
-- so equal scores resolve the same way on every scan. A budget that reshuffled
-- between two equally-good goals would have bots swapping jobs forever.
function AR.allocate(scores, capacities, n)
	scores = scores or {}
	capacities = capacities or {}
	local out, eligible = {}, {}

	for _, g in ipairs(AR.GOALS) do
		out[g] = 0
		if (scores[g] or 0) > 0 and (capacities[g] or 0) > 0 then
			eligible[#eligible + 1] = g
		end
	end
	if #eligible == 0 or (n or 0) <= 0 then return out end

	-- Highest score first; the goal name breaks ties so the order is total.
	table.sort(eligible, function(a, b)
		if scores[a] == scores[b] then return a < b end
		return scores[a] > scores[b]
	end)

	local left = n
	for _, g in ipairs(eligible) do
		if left <= 0 then break end
		out[g] = 1
		left = left - 1
	end

	while left > 0 do
		local best, best_value = nil, -1
		for _, g in ipairs(eligible) do
			if out[g] < capacities[g] then
				local value = scores[g] / (out[g] + 1)
				if value > best_value then best_value, best = value, g end
			end
		end
		-- Every goal is at capacity: the remaining bots are left unallocated on
		-- purpose, so the behaviour layer can still use them for tactical roles.
		if not best then break end
		out[best] = out[best] + 1
		left = left - 1
	end
	return out
end

-- Hand out the actual bots. Keys are sorted first, so the same crew partitions
-- the same way regardless of the order the roster happened to arrive in -- a
-- partition that shuffled between scans would have bots trading jobs mid-stride.
--
-- Sorting is on STRING keys (see the caller), never on raw unit keys: those are
-- userdata in-engine and have no `<` operator.
function AR.partition(bot_keys, quotas)
	local sorted = {}
	for i = 1, #bot_keys do sorted[i] = bot_keys[i] end
	table.sort(sorted)

	local pools, index = {}, 1
	for _, g in ipairs(AR.GOALS) do
		local take = quotas[g] or 0
		local list = {}
		while #list < take and index <= #sorted do
			list[#list + 1] = sorted[index]
			index = index + 1
		end
		pools[g] = list
	end
	return pools
end

--============================================================================
-- manager
--============================================================================

function AR:_opts()
	local C = ALB.C or {}
	return {
		loot_base = C.arb_loot_base or 10,
		loot_per_bag = C.arb_loot_per_bag or 2,
		loot_bag_cap = C.arb_loot_bag_cap or 5,
		loot_escape_bonus = C.arb_loot_escape_bonus or 8,
		loot_staging_factor = C.arb_loot_staging_factor or 0.5,
		loot_danger_factor = C.arb_loot_danger_factor or 0.6,
		task_base = C.arb_task_base or 14,
		task_per_item = C.arb_task_per_item or 6,
	}
end

-- How much non-loot work actually exists this scan. Measured as the coordinator
-- measures it -- the live candidate count across every enabled task type -- so a
-- goal is never allocated bots for work that does not exist. The coordinator
-- recomputes this a moment later; the duplication is one guarded call over a
-- handful of tracked objects, and the alternative (caching it across managers)
-- would couple two layers that are otherwise independent.
function AR:_task_capacity(ctx)
	local n = 0
	local TK = ALB.tasks
	if TK and type(TK.candidates) == "function" then
		local ok, list = pcall(function() return TK:candidates(ctx) end)
		if ok and type(list) == "table" then n = #list end
	end
	-- v5: the interaction driver executes non-loot work too, so its discoverable
	-- targets belong to the same category. Counting only the coordinator's would
	-- allocate zero bots to "tasks" the moment a definition migrates off the task
	-- registry -- silently undoing the arbitration this layer exists for.
	local IN = ALB.interaction
	if IN and type(IN.discoverable) == "function" then
		local oki, m = pcall(function() return IN:discoverable(ctx) end)
		if oki and type(m) == "number" then n = n + m end
	end
	return n
end

-- Live availability, as string keys. Every consumer's pool is intersected with
-- this, so a bot that took a job since the budget was struck cannot be handed out
-- twice.
function AR:_available_keys()
	local out, by_key = {}, {}
	if not (ALB.bots and type(ALB.bots.available) == "function") then return out, by_key end
	local ok, list = pcall(ALB.bots.available)
	if not ok or type(list) ~= "table" then return out, by_key end
	for i = 1, #list do
		local unit = list[i]
		local okk, k = pcall(function() return unit:key() end)
		if okk and k ~= nil then
			local key = tostring(k)
			out[#out + 1] = key
			by_key[key] = unit
		end
	end
	return out, by_key
end

function AR:_clear()
	self._quotas = nil
	self._pools = {}
	self._scores = {}
	if ALB.blackboard then ALB.blackboard:clear("goal_budget") end
end

-- Abstain: no budget this scan, so every consumer falls back to v4 behaviour.
-- Used whenever the arbiter cannot see enough of the mission to divide it
-- responsibly -- guessing would be worse than not arbitrating.
function AR:_abstain()
	if self._quotas ~= nil then self:_clear() end
end

function AR:tick(t)
	if not (ALB.settings and ALB.settings.goal_arbitration) then
		self:_abstain()
		return
	end
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if not (snap and snap.in_heist) then
		self:_abstain()
		return
	end

	local ok, state = pcall(function()
		return ALB.mission_plan and ALB.mission_plan:state()
	end)
	if not ok or type(state) ~= "table" then
		ALB.logger:warn(ALB.logger.SUB.behavior, nil,
			"arbiter abstaining: no planner state (%s)", tostring(state))
		self:_abstain()
		return
	end

	local ctx = { t = t, loud = snap.loud, world = snap }
	local opts = self:_opts()
	-- The planner's state describes the mission; task capacity describes how much
	-- of it is actually actionable right now. Both are needed: a drill that is
	-- pending but untracked is not work anyone can be sent to.
	local scoring_state = {
		loose = state.loose, dests = state.dests,
		escape_available = state.escape_available, threat = state.threat,
		task_work = self:_task_capacity(ctx),
	}

	local scores = {}
	for _, g in ipairs(AR.GOALS) do
		scores[g] = AR.score_goal(g, scoring_state, opts)
	end

	local keys = self:_available_keys()
	local capacities = {
		loot = scoring_state.loose or 0,
		tasks = scoring_state.task_work,
	}
	local quotas = AR.allocate(scores, capacities, #keys)

	self._scores = scores
	self._quotas = quotas
	self._pools = AR.partition(keys, quotas)

	if ALB.blackboard then
		ALB.blackboard:set("goal_budget", {
			t = t or 0, scores = scores, quotas = quotas,
			capacities = capacities, crew = #keys,
		})
	end
end

--== the consumer interface ==================================================

-- The bots allocated to `goal` this scan, or NIL when the arbiter is not
-- arbitrating (switched off, outside a heist, or abstaining). Consumers are
-- written as:
--
--     local free = (ALB.arbiter and ALB.arbiter:pool_for("loot")) or ALB.bots.available()
--
-- so nil falls straight through to the v4 pool. An empty table is a real answer
-- ("this goal gets nobody this scan") and does not fall through.
--
-- The allocation is intersected with live availability on every call, because the
-- budget is struck once per scan but read a phase later.
function AR:pool_for(goal)
	if self._quotas == nil then return nil end
	local allocated = self._pools[goal]
	if not allocated then return {} end

	local _, by_key = self:_available_keys()
	local out = {}
	for i = 1, #allocated do
		local unit = by_key[allocated[i]]
		if unit then out[#out + 1] = unit end
	end
	return out
end

function AR:quota(goal) return self._quotas and self._quotas[goal] or 0 end
function AR:score(goal) return self._scores[goal] or 0 end
function AR:arbitrating() return self._quotas ~= nil end

-- One readable line for the diagnostics dump.
function AR:describe()
	if self._quotas == nil then return "not arbitrating" end
	local parts = {}
	for _, g in ipairs(AR.GOALS) do
		parts[#parts + 1] = string.format("%s=%d (score %.1f)",
			g, self._quotas[g] or 0, self._scores[g] or 0)
	end
	return table.concat(parts, "  ")
end

function AR:on_start() self:_clear() end
function AR:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(AR)
end

return AR
