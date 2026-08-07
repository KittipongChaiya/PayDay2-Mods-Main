-- Auto Loot Bots :: task scheduler manager (v3)
--
-- The predictive planner. Each scan it:
--   1. gathers the free (loot-eligible) bots and the deliverable bags (reusing
--      the v2 scheduler's own filtering + route annotation, so the deliverable
--      set is identical to v2's);
--   2. builds a bot x bag cost matrix via the v3 cost model (v2 score +
--      congestion), pricing unreachable pairs as forbidden;
--   3. solves it for the GLOBALLY optimal assignment (Hungarian), not greedily;
--   4. applies predictive deferral -- holding a long-haul assignment for a scan
--      when a busy bot is about to free up nearer it (workload redistribution);
--   5. starts pickups best-first, honouring the per-tick and concurrent caps.
--
-- Re-solving from scratch every scan is what makes it adaptive: a downed carrier,
-- a secured bag or a moved escape simply changes next scan's inputs. The proven
-- v2 greedy scheduler is retained and used as a fallback for very large problems
-- or when the optimal solver is disabled in options, so behaviour degrades safely.

local ALB = _G.AutoLootBots
local nav = ALB.nav

ALB.task_scheduler = ALB.task_scheduler or ALB.Manager.new("task_scheduler")
local TS = ALB.task_scheduler

-- Remaining-route ETAs for bots currently carrying a bag, for predictive deferral.
function TS:_busy_etas()
	local etas = {}
	for _, bot in ipairs(ALB.bots.carrying_bots()) do
		local job = ALB.jobs.by_bot[bot:key()]
		local dest = job and job.dest
		if dest and dest.nav and dest.nav.nav_seg then
			local r = nav.route(nav.seg_of_unit(bot), dest.nav.nav_seg, bot:position(), dest.nav.pos)
			if r.reachable then etas[#etas + 1] = ALB.predictor.eta_free(r.length) end
		end
	end
	return etas
end

-- Build the cost matrix and a parallel route-length matrix over free x bags.
function TS:_build_matrix(free, bags, ctx, congestion)
	local matrix, route_len = {}, {}
	for i, bot in ipairs(free) do
		matrix[i], route_len[i] = {}, {}
		local bot_seg = nav.seg_of_unit(bot)
		local bot_pos = bot:position()
		for j, bag in ipairs(bags) do
			local fetch = nav.route(bot_seg, bag._nav.nav_seg, bot_pos, bag.pos)
			if fetch.reachable then
				local total = fetch.length + (bag._deliver and bag._deliver.length or 0)
				local safe = fetch.safe and (not bag._deliver or bag._deliver.safe ~= false)
				local cong = ALB.reservation.congestion_of(congestion, bag._dest)
				matrix[i][j] = ALB.cost_model.pair_cost(bag, total, safe, ctx, cong)
				route_len[i][j] = total
			else
				matrix[i][j] = ALB.solver.FORBID
				route_len[i][j] = math.huge
			end
		end
	end
	return matrix, route_len
end

function TS:run(dests)
	local s = ALB.settings
	-- Fallback to the proven greedy scheduler when the optimal path is disabled.
	if not s.use_optimal_assignment then return ALB.scheduler:run(dests) end

	local cap = s.max_looters or 0
	local active = ALB.jobs:active_count()
	if cap > 0 and active >= cap then return 0 end

	-- v5: take the loot goal's allocated share when the arbiter is arbitrating;
	-- otherwise the full available pool, exactly as v4 did. `pool_for` returns nil
	-- (not an empty table) when arbitration is off, so this falls straight
	-- through. Everything below is unchanged -- the arbiter decides how many bots
	-- loot gets, this scheduler still decides optimally which bag each one takes.
	local free = (ALB.arbiter and ALB.arbiter:pool_for("loot")) or ALB.bots.available()
	free = ALB.priorities:filter_loot_candidates(free)
	if #free == 0 then return 0 end

	local loose = ALB.bags.find_loose()
	if #loose == 0 then return 0 end

	local bags = ALB.scheduler:_deliverable_bags(loose, dests)
	if #bags == 0 then return 0 end

	-- Guard the O(n^3) solver: fall back to greedy for very large problems.
	if (#free * #bags) > (ALB.C.solver_max_cells or 400) then
		return ALB.scheduler:run(dests)
	end

	local ctx = { loud = ALB.scheduler:_is_loud(), cap = cap, active = active }
	local congestion = ALB.reservation:build_congestion()
	local matrix, route_len = self:_build_matrix(free, bags, ctx, congestion)

	local matches = ALB.solver.min_cost_assign(matrix, #free, #bags)
	table.sort(matches, function(a, b) return a.cost < b.cost end)

	-- Predictive deferral inputs (only relevant if any bot is busy).
	local min_busy_eta = ALB.predictor.min_eta(self:_busy_etas())
	local defer_enabled = s.predictive_defer and min_busy_eta < math.huge

	local assigned, deferred = 0, 0
	for _, m in ipairs(matches) do
		if assigned >= ALB.C.max_assign_per_tick then break end
		if cap > 0 and (active + assigned) >= cap then break end
		local bag = bags[m.col]
		if not ALB.assignment:is_bag_reserved(bag.key) then
			local hold = false
			if defer_enabled and deferred < (ALB.C.max_defer_per_tick or 1) then
				if ALB.predictor.should_defer(route_len[m.row][m.col], min_busy_eta,
					{ horizon = ALB.C.defer_horizon, long_route = ALB.C.defer_long_route }) then
					hold = true
					deferred = deferred + 1
				end
			end
			if not hold and ALB.jobs:start_pickup(free[m.row], bag) then
				assigned = assigned + 1
			end
		end
	end

	if assigned > 0 then
		ALB.logger:info(ALB.logger.SUB.scheduler, nil, "%s", "optimal assigned " .. assigned .. " bag(s)" ..
			(deferred > 0 and (", deferred " .. deferred) or ""))
	end
	return assigned
end

if ALB.registry then ALB.registry:register(TS) end
