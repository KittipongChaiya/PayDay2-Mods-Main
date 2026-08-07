-- Auto Loot Bots :: navigation manager (v3)
--
-- Builds on the v2 nav primitives (nav.lua, untouched: cached lookups, budgeted
-- coarse routing, danger checks) and adds the resilience + optimisation layer:
--   * stuck detection   -- watches every bot on one of our jobs and notices when
--                          it stops making progress while still far from its
--                          target (vanilla pathing occasionally wedges on doors,
--                          other units or geometry).
--   * obstacle recovery -- re-issues the bot's current objective, forcing vanilla
--                          to recompute a fresh path. Rate-limited per bot and
--                          only ever applied to our own tagged objectives, so it
--                          never fights the player or vanilla Team AI.
--   * path smoothing     -- pure string-pull / collinear simplification used to
--                          sharpen distance estimates and place staging points
--                          (advisory only -- movement stays on vanilla pathing).
--   * route selection    -- choose the best of several candidate routes (e.g. to
--                          different reachable drop-offs), preferring safe+short.
--   * moving-target aware -- detect when a drop-off has moved enough to warrant a
--                          delivery refresh (consumed by the delivery manager).
--
-- The heavy geometry helpers are pure and unit-tested; the monitor only runs over
-- the small set of active jobs, at scan rate, and is fully guarded.

local ALB = _G.AutoLootBots

ALB.navigation = ALB.navigation or ALB.Manager.new("navigation")
local N = ALB.navigation

N._track = N._track or {}        -- bot_key -> { last_pos, stuck_time, last_recover }
N._stuck_recoveries = N._stuck_recoveries or 0
N._last_tick = nil

--============================================================================
-- pure geometry / decision helpers (unit tested)
--============================================================================

-- Perpendicular distance of point p from the infinite line a->b (for collinearity
-- testing). Degenerates to distance(p, a) when a and b coincide.
function N._point_line_dist(p, a, b)
	local abx, aby, abz = b.x - a.x, b.y - a.y, b.z - a.z
	local ab2 = abx * abx + aby * aby + abz * abz
	if ab2 <= 1e-9 then return mvector3.distance(p, a) end
	local t = ((p.x - a.x) * abx + (p.y - a.y) * aby + (p.z - a.z) * abz) / ab2
	local cx, cy, cz = a.x + abx * t, a.y + aby * t, a.z + abz * t
	local dx, dy, dz = p.x - cx, p.y - cy, p.z - cz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

function N.path_length(points)
	local total = 0
	for i = 2, #points do total = total + mvector3.distance(points[i - 1], points[i]) end
	return total
end

-- Simplify a coarse path: drop interior points that lie (within eps) on the line
-- through their neighbours, then optionally string-pull using an injected
-- line-of-sight predicate los_fn(a, b) -> bool. Endpoints are always preserved
-- and the result never longer than the input. Advisory only.
function N.smooth_path(points, los_fn, eps)
	if #points <= 2 then
		local copy = {}
		for i = 1, #points do copy[i] = points[i] end
		return copy
	end
	eps = eps or 1.0
	local out = { points[1] }
	for i = 2, #points - 1 do
		if N._point_line_dist(points[i], out[#out], points[i + 1]) > eps then
			out[#out + 1] = points[i]
		end
	end
	out[#out + 1] = points[#points]

	if type(los_fn) == "function" and #out > 2 then
		local pulled = { out[1] }
		local anchor = 1
		local i = 2
		while i <= #out do
			if i == #out then
				pulled[#pulled + 1] = out[i]
				break
			end
			if los_fn(out[anchor], out[i + 1]) then
				i = i + 1 -- anchor can see past out[i]; drop it
			else
				pulled[#pulled + 1] = out[i]
				anchor = i
				i = i + 1
			end
		end
		out = pulled
	end
	return out
end

-- Choose the best of several candidate routes. Each candidate is
-- { reachable, length, safe }. Unreachable / infinite candidates are ignored; an
-- unsafe route is only chosen when no safe route is available (heavy penalty).
function N.pick_route(candidates, opts)
	opts = opts or {}
	local danger_penalty = opts.danger_penalty or 1e12
	local best, best_score
	for _, c in ipairs(candidates) do
		if c.reachable ~= false and c.length and c.length < math.huge then
			local score = c.length + ((c.safe == false) and danger_penalty or 0)
			if not best_score or score < best_score then
				best_score = score
				best = c
			end
		end
	end
	return best
end

-- Has a target moved far enough since it was last acted on to warrant a refresh?
function N.target_moved(prev, cur, threshold)
	if not prev or not cur then return false end
	return mvector3.distance(prev, cur) > (threshold or 300)
end

-- Update a per-bot progress track with the latest position over dt seconds and
-- report whether the bot is now considered stuck. Pure: operates on the passed
-- track table and plain vectors.
function N._eval_stuck(track, pos, dt, opts)
	opts = opts or {}
	local moved = math.huge
	if track.last_pos then moved = mvector3.distance(track.last_pos, pos) end
	-- Store a real Vector3 (not a bare {x,y,z} table): last_pos is fed back into
	-- the native mvector3.distance above on the next sample, and surfaced via
	-- recent_stuck_positions() into clear_path's distance math. The engine's native
	-- mvector3.* require Vector3 userdata and access-violate (CTD) on a plain table.
	track.last_pos = Vector3(pos.x, pos.y, pos.z)
	if moved < (opts.sample_move or 60) then
		track.stuck_time = (track.stuck_time or 0) + (dt or 0)
	else
		track.stuck_time = 0
	end
	return (track.stuck_time or 0) >= (opts.stuck_time or 1.5)
end

--============================================================================
-- monitor (engine integration)
--============================================================================

-- The position a bot on this job should currently be travelling toward, or nil
-- when it is not travelling under our orders at all.
--
-- The phase check on `deliver` is not redundant, and leaving it out cost real
-- behaviour: `job.dest` is set when a delivery starts and is NEVER cleared, so a
-- bot that later enters `await_dest` (carrying a bag with no reachable drop-off,
-- which is correct and deliberate) still has a truthy, stale `dest`. Without the
-- phase guard the monitor believed the bot should be walking there, watched it
-- stand still, and issued a pathing recovery every few seconds for as long as the
-- mission had nowhere to deliver -- observed at nearly three minutes in a live
-- heist. A bot holding on purpose is not a stuck bot.
function N._job_target(job)
	if job.phase == "pickup" then
		return ALB.util.is_alive(job.bag_unit) and job.bag_unit:position() or nil
	end
	if job.phase == "deliver" and job.dest then
		return job.dest.pos or (job.dest.nav and job.dest.nav.pos)
	end
	return nil
end

function N:_monitor(job, t, dt)
	local bot = job.bot_unit
	if not ALB.util.is_alive(bot) then
		self._track[job.bot_key] = nil
		return
	end
	if ALB.bots.is_incapacitated(bot) or ALB.bots.is_player_commanded(bot) then
		self._track[job.bot_key] = nil
		return
	end
	local target = N._job_target(job)
	if not target then
		self._track[job.bot_key] = nil
		return
	end
	local pos = bot:position()
	if mvector3.distance(pos, target) <= (ALB.C.stuck_arrive_radius or 200) then
		self._track[job.bot_key] = nil -- arriving, not en route
		return
	end
	local track = self._track[job.bot_key]
	if not track then
		track = {}
		self._track[job.bot_key] = track
	end
	local stuck = N._eval_stuck(track, pos, dt, {
		sample_move = ALB.C.stuck_sample_move,
		stuck_time = ALB.C.stuck_time,
	})
	if stuck and (t - (track.last_recover or -math.huge)) > (ALB.C.stuck_recover_cooldown or 3) then
		track.last_recover = t
		track.stuck_time = 0
		self._stuck_recoveries = self._stuck_recoveries + 1
		ALB.logger:warn(ALB.logger.SUB.nav,
			{ bot = job.bot_key, task = job.id, bag = job.bag_key, ai_state = job.phase },
			"stuck during %s; issuing recovery", tostring(job.phase))
		ALB.util.try(function() ALB.jobs:reissue_current(job) end, "nav recover")
	end
end

function N:tick(t)
	local dt = 0
	if self._last_tick then dt = t - self._last_tick end
	self._last_tick = t
	-- Skip the first tick and any absurd gap (pause / load), where dt is
	-- meaningless for progress accounting.
	if dt <= 0 or dt > 5 then return end
	local jobs = ALB.jobs and ALB.jobs.by_bot
	if not jobs then return end
	for _, job in pairs(jobs) do
		ALB.util.try(function() self:_monitor(job, t, dt) end, "nav monitor")
	end
end

function N:stuck_recoveries() return self._stuck_recoveries end

-- Positions of bots that were recently recovered from being stuck (within
-- `window` seconds). Consumed by the clear_path behaviour to send help.
function N:recent_stuck_positions(now, window)
	window = window or 4.0
	local out = {}
	for _, tr in pairs(self._track) do
		if tr.last_recover and tr.last_pos and (now - tr.last_recover) <= window then
			out[#out + 1] = tr.last_pos
		end
	end
	return out
end

function N:on_start()
	self._track = {}
	self._last_tick = nil
	self._stuck_recoveries = 0
end

function N:on_stop()
	self._track = {}
end

if ALB.registry then ALB.registry:register(N) end
