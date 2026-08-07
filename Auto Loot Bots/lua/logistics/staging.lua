-- Auto Loot Bots :: staging planner (v3 cooperative logistics)
--
-- Staging breaks a very long delivery into cooperative hops: a carrier drops the
-- bag at a safe forward point on the route, and the scheduler then assigns the
-- next leg to whichever bot is best placed to finish it -- a relay chain through
-- ground points rather than a single long haul. This module is the PURE planning
-- part (decide whether to stage, and pick the point); the delivery manager drives
-- the drop and re-assignment, and the hop count is capped so a bag always
-- progresses toward the drop-off.

local ALB = _G.AutoLootBots

ALB.staging = ALB.staging or {}
local S = ALB.staging

-- Only worth staging a genuinely long route.
function S.should_stage(route_len, opts)
	return (route_len or 0) >= ((opts and opts.min_route) or 8000)
end

-- How much closer to `dest` is `node` than `start`, as a fraction of the start
-- distance. Used to guarantee a staging hop makes real forward progress.
function S.progress_fraction(start, node, dest)
	local d0 = mvector3.distance(start, dest)
	if d0 <= 0 then return 0 end
	return (d0 - mvector3.distance(node, dest)) / d0
end

-- Choose a staging point from an ordered list of route `nodes` (start .. dest).
-- Targets a node ~`frac` of the way along, searching outward for one that is safe
-- (opts.is_safe(node), default safe) and makes at least opts.progress_min forward
-- progress toward `dest`. Returns the node position, or nil if none qualifies.
function S.pick_point(nodes, dest_pos, opts)
	if not nodes or #nodes < 3 then return nil end
	opts = opts or {}
	local frac = opts.frac or 0.6
	local progress_min = opts.progress_min or 0.2
	local is_safe = opts.is_safe
	local n = #nodes
	local start = nodes[1]
	local target_i = math.max(2, math.min(n - 1, math.floor(frac * n + 0.5)))

	-- Visit target_i first, then spiral outward, staying on interior nodes.
	local order = { target_i }
	for d = 1, n do
		if target_i - d >= 2 then order[#order + 1] = target_i - d end
		if target_i + d <= n - 1 then order[#order + 1] = target_i + d end
	end

	for _, i in ipairs(order) do
		local node = nodes[i]
		local safe = (not is_safe) or is_safe(node)
		if safe and S.progress_fraction(start, node, dest_pos) >= progress_min then
			return node
		end
	end
	return nil
end
