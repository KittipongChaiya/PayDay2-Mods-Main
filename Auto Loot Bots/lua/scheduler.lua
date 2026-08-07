-- Auto Loot Bots :: scoring + scheduler
--
-- scoring    turns a candidate (bag, route, safety) into a single priority
--            number from configurable weights (value, efficiency, distance,
--            mission progression, escape availability, danger).
-- scheduler  each scan, scores every available-bot x deliverable-bag pairing and
--            assigns greedily best-first, one bag per bot and one bot per bag, so
--            no two bots share a target and no bot sits idle while work remains.
--
-- Reservation + failover live in jobs.lua (reconcile recovers bags from failed
-- carriers); re-scoring from scratch each tick is what makes assignment adaptive.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger
local util = ALB.util
local nav = ALB.nav
local A = ALB.assignment

--============================================================================
-- scoring
--============================================================================
ALB.scoring = ALB.scoring or {}
local scoring = ALB.scoring

local VALUE_REF = 10000   -- value scale (a typical bag) for normalisation
local ROUTE_REF = 10000   -- route scale (~100 m) for normalisation

-- Bonus when the bag is (still) a mandatory objective bag.
function scoring.mandatory_bonus(bag)
	local loot = managers.loot
	if not loot or not loot.get_mandatory_bags_data then return 0 end
	local data = loot:get_mandatory_bags_data()
	if not data or not data.amount or data.amount <= 0 then return 0 end
	local have = loot.get_secured_mandatory_bags_amount and loot:get_secured_mandatory_bags_amount() or 0
	if have >= data.amount then return 0 end
	-- "none" (and nil) is the game's "any bag counts" wildcard for mandatory
	-- objectives; only a real, specific carry_id restricts the match.
	if data.carry_id and data.carry_id ~= "none" and bag.carry_id ~= data.carry_id then return 0 end
	return 1
end

-- Priority score for delivering `bag` over a total route of `total_route` cm,
-- where `safe` is whether that route stays out of unsafe areas.
function scoring.score(bag, total_route, safe, ctx)
	local s = ALB.settings
	local nv = math.min((bag.value or 0) / VALUE_REF, 3)
	local nr = total_route / ROUTE_REF
	local eff = math.min(nv / math.max(nr, 0.1), 5)

	local score = s.w_value * nv + s.w_efficiency * eff - s.w_distance * nr
	score = score + s.w_mission * scoring.mandatory_bonus(bag)

	local dest_kind = bag._dest and bag._dest.kind
	if dest_kind == "vehicle" or dest_kind == "zipline" then
		score = score + s.w_escape          -- prefer routing to the actual escape when present
	end
	if ctx.loud and s.danger_avoidance and not safe then
		score = score - s.w_danger
	end
	return score
end

--============================================================================
-- scheduler
--============================================================================
ALB.scheduler = ALB.scheduler or {}
local scheduler = ALB.scheduler

function scheduler:_is_loud()
	local g = managers.groupai and managers.groupai:state()
	if g and g.whisper_mode then return not g:whisper_mode() end
	return true
end

-- Keep only bags that are unreserved, not blacklisted, reachable, and have a
-- reachable drop-off right now; annotate each with its destination + deliver leg.
function scheduler:_deliverable_bags(loose, dests)
	local out = {}
	for _, bag in ipairs(loose) do
		if not A:is_bag_reserved(bag.key) and not A:deposits_exhausted(bag.key) then
			bag._nav = nav.data_from_pos(bag.pos)
			if bag._nav and bag._nav.nav_seg then
				local dest = ALB.destinations.best_for(bag.pos, bag._nav.nav_seg, dests)
				if dest and dest.nav and dest.nav.nav_seg then
					bag._dest = dest
					-- Always recompute this bag's deliver leg (route cache makes it
					-- cheap) so we never reuse a route annotated for another bag.
					bag._deliver = nav.route(bag._nav.nav_seg, dest.nav.nav_seg, bag.pos, dest.nav.pos)
					out[#out + 1] = bag
				end
			end
		end
	end
	return out
end

-- Score every (bot, bag) pairing.
function scheduler:_score_pairs(free_bots, bags, ctx)
	local pairs_list = {}
	for _, bot in ipairs(free_bots) do
		local bot_seg = nav.seg_of_unit(bot)
		local bot_pos = bot:position()
		for _, bag in ipairs(bags) do
			local fetch = nav.route(bot_seg, bag._nav.nav_seg, bot_pos, bag.pos)
			if fetch.reachable then
				local total = fetch.length + (bag._deliver and bag._deliver.length or 0)
				local safe = fetch.safe and (not bag._deliver or bag._deliver.safe ~= false)
				pairs_list[#pairs_list + 1] = {
					bot = bot,
					bag = bag,
					score = scoring.score(bag, total, safe, ctx),
				}
			end
		end
	end
	table.sort(pairs_list, function(a, b) return a.score > b.score end)
	return pairs_list
end

-- Greedy best-first assignment: one bag per bot, one bot per bag, honouring the
-- per-tick and concurrent-looter caps.
function scheduler:_assign(pairs_list, ctx)
	local used_bot, used_bag = {}, {}
	local assigned = 0
	for _, p in ipairs(pairs_list) do
		if assigned >= ALB.C.max_assign_per_tick then break end
		if ctx.cap > 0 and (ctx.active + assigned) >= ctx.cap then break end
		local bot_key, bag_key = p.bot:key(), p.bag.key
		if not used_bot[bot_key] and not used_bag[bag_key] and not A:is_bag_reserved(bag_key) then
			if ALB.jobs:start_pickup(p.bot, p.bag) then
				used_bot[bot_key] = true
				used_bag[bag_key] = true
				assigned = assigned + 1
			end
		end
	end
	return assigned
end

-- Entry point: assign free bots to the best available bags this scan.
function scheduler:run(dests)
	local s = ALB.settings
	local cap = s.max_looters or 0
	local active = ALB.jobs:active_count()
	if cap > 0 and active >= cap then return 0 end

	-- v5: same arbiter hand-off as the optimal planner, so the greedy fallback
	-- path honours the budget too -- otherwise disabling the optimal solver would
	-- silently disable arbitration with it.
	local free = (ALB.arbiter and ALB.arbiter:pool_for("loot")) or ALB.bots.available()
	free = ALB.priorities:filter_loot_candidates(free)   -- drop bots that should be reviving etc.
	if #free == 0 then return 0 end

	local loose = ALB.bags.find_loose()
	if #loose == 0 then return 0 end

	local bags = self:_deliverable_bags(loose, dests)
	if #bags == 0 then return 0 end

	local ctx = { loud = self:_is_loud(), cap = cap, active = active }
	local pairs_list = self:_score_pairs(free, bags, ctx)
	local n = self:_assign(pairs_list, ctx)
	if n > 0 then L:info(L.SUB.scheduler, nil, "greedy assigned %d bag(s)", n) end
	return n
end
