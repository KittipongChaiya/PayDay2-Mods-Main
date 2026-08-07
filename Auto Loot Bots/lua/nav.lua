-- Auto Loot Bots :: navigation (lookups, caching, routing, danger)
--
-- Central place for everything navmesh-related, with caching so the controller
-- can score many (bot, bag, drop-off) combinations per scan without hammering
-- the engine:
--   * position -> nav data cache (avoids repeat create_nav_tracker calls)
--   * coarse route cache (reachability + length + safety), budgeted per tick
--   * danger check via GroupAIStateBase:is_nav_seg_safe
--
-- All engine calls are guarded; on any failure we degrade to a cheap
-- straight-line estimate rather than failing the tick.

local ALB = _G.AutoLootBots
local util = ALB.util

ALB.nav = ALB.nav or {}
local nav = ALB.nav

nav._navcache = nav._navcache or {}     -- pos-key -> { t, data }
nav._routecache = nav._routecache or {} -- "from:to" -> { t, reachable, length, safe }
nav._route_budget = 0                   -- coarse searches left this tick

local function now()
	return TimerManager:game():time()
end

function nav.ready()
	return managers.navigation and managers.navigation:is_data_ready() and true or false
end

-- Coarse position key so nearby lookups share a cache entry.
local function pos_key(pos)
	local g = ALB.C.nav_cache_grid
	return math.floor(pos.x / g) .. "_" .. math.floor(pos.y / g) .. "_" .. math.floor(pos.z / g)
end

-- Resolve a world position to { nav_seg, pos (on-mesh), area }, or nil if the
-- position is off the navmesh (unreachable). Cached briefly by rounded position.
function nav.data_from_pos(pos)
	if not pos or not nav.ready() then return nil end
	local key = pos_key(pos)
	local cached = nav._navcache[key]
	local t = now()
	if cached and (t - cached.t) < ALB.C.nav_cache_ttl then
		return cached.data
	end
	-- The second argument is `allow_disabled`: it permits a tracker on a nav
	-- segment the mission has currently switched off, rather than snapping to the
	-- nearest mesh point. Retrying with it is what makes objects mounted on or
	-- behind mission-controlled geometry addressable -- a thermal drill on a vault
	-- door sits in exactly such a segment, and the strict lookup returns nil, so
	-- the coordinator could never path a bot to it and the drill was silently
	-- unfixable. The strict lookup is still tried first, so ordinary positions are
	-- unaffected and nothing routes through a disabled area unless there is no
	-- other answer.
	local tracker = managers.navigation:create_nav_tracker(pos, false)
	if not tracker then
		tracker = managers.navigation:create_nav_tracker(pos, true)
	end
	if not tracker then return nil end
	local nav_seg = tracker:nav_segment()
	local field_pos = tracker:field_position()
	managers.navigation:destroy_nav_tracker(tracker)
	if not nav_seg then return nil end
	local gstate = managers.groupai and managers.groupai:state()
	local area = gstate and gstate:get_area_from_nav_seg_id(nav_seg)
	local data = { nav_seg = nav_seg, pos = field_pos or pos, area = area }
	nav._navcache[key] = { t = t, data = data }
	return data
end

-- The nav segment a unit currently stands in.
function nav.seg_of_unit(unit)
	local mov = unit.movement and unit:movement()
	local tr = mov and mov.nav_tracker and mov:nav_tracker()
	if tr and tr.nav_segment then
		local seg = tr:nav_segment()
		if seg then return seg end
	end
	local d = nav.data_from_pos(unit:position())
	return d and d.nav_seg or nil
end

-- Is a nav segment currently safe (no active enemy presence in its area)?
-- Defaults to safe when the check is unavailable so we never over-restrict.
function nav.seg_safe(nav_seg)
	if not nav_seg then return true end
	local gstate = managers.groupai and managers.groupai:state()
	if not gstate or not gstate.is_nav_seg_safe then return true end
	local ok, safe = pcall(function() return gstate:is_nav_seg_safe(nav_seg) end)
	if not ok then return true end
	return safe and true or false
end

-- Refill the per-tick synchronous-coarse-search budget. Called once per scan.
function nav.begin_tick()
	nav._route_budget = ALB.C.max_route_scores_per_tick
end

-- Sum straight-line distance along a coarse path's node positions.
local function path_length(path, from_pos)
	local total, prev = 0, from_pos
	for _, node in ipairs(path) do
		local p = node[2]   -- coarse node = { seg } or { seg, pos }
		if p then
			if prev then total = total + util.dis(prev, p) end
			prev = p
		else
			total = total + ALB.C.segment_len_estimate
		end
	end
	if total > 0 then return total end
	return #path * ALB.C.segment_len_estimate
end

-- A route is safe only if none of its segments sit in an unsafe area.
local function path_safe(path)
	for _, node in ipairs(path) do
		if node[1] and not nav.seg_safe(node[1]) then return false end
	end
	return true
end

-- Estimate a coarse route between two nav segments:
--   { reachable = bool, length = number, safe = bool, estimated = bool? }
-- Budgeted + cached; falls back to a straight-line estimate when the budget is
-- spent, so scoring always gets a usable number.
function nav.route(from_seg, to_seg, from_pos, to_pos)
	if not from_seg or not to_seg then
		return { reachable = false, length = math.huge, safe = true }
	end
	if from_seg == to_seg then
		local len = (from_pos and to_pos) and util.dis(from_pos, to_pos) or 0
		return { reachable = true, length = len, safe = nav.seg_safe(to_seg) }
	end
	local key = from_seg .. ":" .. to_seg
	local cached = nav._routecache[key]
	local t = now()
	if cached and (t - cached.t) < ALB.C.route_cache_ttl then
		return cached
	end
	local result
	if nav._route_budget > 0 and managers.navigation and managers.navigation.search_coarse then
		nav._route_budget = nav._route_budget - 1
		local path = util.try(function()
			return managers.navigation:search_coarse({ from_seg = from_seg, to_seg = to_seg, id = "ALB_route" })
		end, "coarse route")
		if path and #path > 0 then
			result = { reachable = true, length = path_length(path, from_pos), safe = path_safe(path), t = t }
		else
			result = { reachable = false, length = math.huge, safe = true, t = t }
		end
	else
		-- Budget spent: cheap straight-line proxy. Marked reachable so a valid
		-- nav segment isn't wrongly discarded; scoring just uses the distance.
		local len = (from_pos and to_pos) and util.dis(from_pos, to_pos) or ALB.C.segment_len_estimate
		result = { reachable = true, length = len, safe = nav.seg_safe(to_seg), t = t, estimated = true }
	end
	nav._routecache[key] = result
	return result
end

-- v3: return the world positions of a coarse route's nodes (start .. end), for
-- staging-point selection. Budgeted like nav.route and fully guarded; returns nil
-- if unavailable so callers degrade gracefully.
function nav.coarse_nodes(from_seg, to_seg, from_pos, to_pos)
	if not from_seg or not to_seg or from_seg == to_seg then return nil end
	if nav._route_budget <= 0 then return nil end
	if not (managers.navigation and managers.navigation.search_coarse) then return nil end
	nav._route_budget = nav._route_budget - 1
	local path = util.try(function()
		return managers.navigation:search_coarse({ from_seg = from_seg, to_seg = to_seg, id = "ALB_stage" })
	end, "coarse nodes")
	if not path or #path == 0 then return nil end
	local nodes = {}
	if from_pos then nodes[#nodes + 1] = from_pos end
	for _, node in ipairs(path) do
		local p = node[2]
		if p then nodes[#nodes + 1] = p end
	end
	if to_pos then nodes[#nodes + 1] = to_pos end
	return (#nodes >= 2) and nodes or nil
end

-- Drop stale cache entries so the tables can't grow unbounded across a heist.
function nav.prune()
	local t = now()
	for k, v in pairs(nav._navcache) do
		if (t - v.t) > (ALB.C.nav_cache_ttl * 4) then nav._navcache[k] = nil end
	end
	for k, v in pairs(nav._routecache) do
		if (t - (v.t or 0)) > (ALB.C.route_cache_ttl * 4) then nav._routecache[k] = nil end
	end
end
