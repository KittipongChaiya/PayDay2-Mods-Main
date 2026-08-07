-- Auto Loot Bots :: mission coordinator (v4)
--
-- The generalisation of the v3 task_scheduler from "assign bots to loot bags" to
-- "assign the globally-best *task* to every available bot" across every task type
-- modules contribute (drills, ECMs, interactions, deploys, cover, ...). It reuses
-- the same optimal machinery as v3: price every (bot x candidate) pair, then solve
-- one minimum-cost assignment with the Hungarian solver -- but over the unified
-- candidate pool from ALB.tasks instead of a single hard-coded work kind.
--
-- Preserving the stable systems (the core v4 promise): the coordinator does NOT
-- take over loot. Loot keeps flowing through the proven v3 task_scheduler/jobs
-- path; the coordinator only assigns the *additive* v4 task types. Its central
-- invariant, asserted by tests and the self-test, is that with no task type
-- enabled (Phase 0, or every module off -- the default) tick() assigns nothing and
-- the loot flow is unchanged. Task types register at load, so tick() short-circuits
-- on `tasks:any_enabled` rather than on the type count.
--
-- Shared execution goes through the blackboard: a resource is claimed before its
-- task runs (so two bots never target one drill/ECM) and released if the task
-- fails, so it can be retried. Every engine-touching read is guarded.

local ALB = _G.AutoLootBots

-- Idempotent construction, matching every other manager: reuse the existing
-- instance if this module is ever re-executed so the registry's reference and any
-- future per-instance state are preserved.
ALB.coordinator = ALB.coordinator or (ALB.Manager and ALB.Manager.new("coordinator")) or { name = "coordinator", enabled = true }
local CO = ALB.coordinator

-- Build the (bot x candidate) matching, best-first, using the pure Hungarian
-- solver. A pair is forbidden (never matched) when the bot can't take the
-- candidate or the type can't price it. Returns { { bot=, cand=, cost= }, ... }
-- sorted by ascending cost. Pure: no engine access, so it is unit-tested directly.
function CO.plan(bots, cands, ctx)
	local solver, tasks = ALB.solver, ALB.tasks
	if not solver or not tasks then return {} end
	local rows, cols = #bots, #cands
	if rows == 0 or cols == 0 then return {} end
	local matrix = {}
	for i = 1, rows do
		local row = {}
		local b = bots[i]
		for j = 1, cols do
			local cand = cands[j]
			local cost = solver.FORBID
			if tasks:can_assign(b, cand, ctx) then
				local c = tasks:cost(b, cand, ctx)
				if c ~= nil then cost = c end
			end
			row[j] = cost
		end
		matrix[i] = row
	end
	local matches = solver.min_cost_assign(matrix, rows, cols)
	local out = {}
	for _, m in ipairs(matches) do
		out[#out + 1] = { bot = bots[m.row], cand = cands[m.col], cost = m.cost }
	end
	table.sort(out, function(a, b) return a.cost < b.cost end)
	return out
end

-- Available bots not otherwise committed. Reuses the shared sensor set (same pool
-- the loot scheduler draws from), guarded so a sensor hiccup yields an empty list
-- rather than an error.
function CO:_available_bots()
	-- v5: the task goal's allocated share when the arbiter is arbitrating. Returns
	-- nil when arbitration is off, so this falls through to the v4 pool below and
	-- the coordinator's own optimal matching is untouched either way.
	if ALB.arbiter then
		local pool = ALB.arbiter:pool_for("tasks")
		if pool then return pool end
	end
	if ALB.bots and type(ALB.bots.available) == "function" then
		local ok, list = pcall(ALB.bots.available)
		if ok and type(list) == "table" then return list end
	end
	return {}
end

-- The per-scan decision context handed to every task type's candidates/cost/
-- can_assign. loud is derived from the group AI whisper mode when present.
--
-- v5: prefer the world model's fused snapshot, so a task type reasons over the
-- same mission picture as the behaviour and planning layers. `world` is passed
-- through for v5 task types; `loud` stays exactly where v4 types expect it. The
-- original local derivation remains as the fallback for when the world model is
-- switched off or has not ticked yet, so this is purely additive.
function CO:_build_ctx(t)
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if snap and snap.in_heist then
		return { t = t, loud = snap.loud, world = snap }
	end
	local loud = false
	local ok, res = pcall(function()
		local m = rawget(_G, "managers")
		local gs = m and m.groupai and m.groupai.state and m.groupai:state()
		if gs and gs.whisper_mode then return not gs:whisper_mode() end
		return false
	end)
	if ok then loud = res and true or false end
	return { t = t, loud = loud }
end

-- One coordination pass. Inert (returns 0) whenever nothing is registered, so v3
-- behaviour is untouched until a module opts in. Otherwise: gather bots, collect
-- this scan's candidate tasks, solve the optimal matching, and execute best-first
-- up to the per-tick cap -- claiming each task's resource on the blackboard first
-- and releasing it if execution fails. Returns the number of tasks started.
function CO:tick(t)
	local tasks = ALB.tasks
	if not tasks or tasks:count() == 0 then return 0 end   -- inert: v3 unchanged
	if not ALB.solver then return 0 end
	local now = t or 0
	local ctx = self:_build_ctx(t)
	-- Release finished/invalid/timed-out task instances before assigning, so their
	-- resources and bots return to the pool.
	tasks:reconcile(now, ctx)
	-- With every module disabled there is nothing to assign: skip the bot gather so
	-- the coordinator stays effectively inert (task types register at load, so the
	-- count>0 guard above no longer catches this).
	if not tasks:any_enabled(ctx) then return 0 end
	local bots = self:_available_bots()
	if #bots == 0 then return 0 end
	local cands = tasks:candidates(ctx)
	if #cands == 0 then return 0 end

	local plan = CO.plan(bots, cands, ctx)
	local cap = (ALB.C and ALB.C.max_assign_per_tick) or 2
	local assigned, used = 0, {}
	for _, m in ipairs(plan) do
		if assigned >= cap then break end
		local bkey = m.bot:key()
		if not used[bkey] then
			-- start() claims the resource, runs the task, and tracks the instance;
			-- returns nil if the resource was taken or execution failed.
			if tasks:start(m.bot, m.cand, now) then
				used[bkey] = true
				assigned = assigned + 1
			end
		end
	end
	if assigned > 0 then
		ALB.logger:info(ALB.logger.SUB.tasks, nil, "coordinator assigned %d task(s)", assigned)
	end
	return assigned
end

-- Reset per-heist coordination state: drop any tracked task instances (claims are
-- owned by the blackboard, which the controller resets centrally on activate).
function CO:on_start() if ALB.tasks then ALB.tasks:reset_active() end end
function CO:on_stop() if ALB.tasks then ALB.tasks:reset_active() end end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(CO)
end

return CO
