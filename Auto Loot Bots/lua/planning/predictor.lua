-- Auto Loot Bots :: predictor (v3 planning)
--
-- Lightweight lookahead for workload redistribution. The optimal solver assigns
-- the currently-free bots, but sometimes the better plan is to WAIT: if a bot is
-- about to finish its delivery and become free near a far bag, committing a
-- distant idle bot to that long haul now is wasteful. The predictor estimates how
-- soon busy bots free up and advises deferring only long-haul assignments when a
-- soon-to-be-free bot can pick them up instead.
--
-- All pure and deterministic (no engine calls): the scheduler feeds it remaining
-- route lengths it already computed.

local ALB = _G.AutoLootBots

ALB.predictor = ALB.predictor or {}
local P = ALB.predictor

-- Estimated seconds for a bot to traverse `remaining_len` cm at run speed.
function P.eta_free(remaining_len, speed)
	speed = math.max(speed or (ALB.C and ALB.C.bot_speed_estimate) or 400, 1)
	return (remaining_len or 0) / speed
end

-- Smallest ETA in a list of busy-bot ETAs (math.huge when none are busy).
function P.min_eta(etas)
	local m = math.huge
	for _, e in ipairs(etas) do
		if e < m then m = e end
	end
	return m
end

-- Should a candidate assignment be deferred this scan? Only when a busy bot is
-- about to free up (within `horizon` s) AND the candidate is a long haul (route
-- >= `long_route`), so waiting for the freeing bot is likely the better plan.
-- Conservative: it only ever delays a long assignment by a scan, never mis-routes.
function P.should_defer(match_route_len, min_busy_eta, opts)
	opts = opts or {}
	local horizon = opts.horizon or 3.0
	local long_route = opts.long_route or 8000
	return (min_busy_eta <= horizon) and ((match_route_len or 0) >= long_route)
end
