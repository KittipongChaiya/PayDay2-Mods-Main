-- Auto Loot Bots :: unit tests for the navigation manager (pure helpers)

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("sensors.lua")
mock.load("nav.lua")
mock.load("managers/navigation.lua")

local ALB = _G.AutoLootBots
local N = ALB.navigation
local V = _G.Vector3

T.test("point-line distance: on-line is ~0, off-line is the offset", function()
	T.near(N._point_line_dist(V(1, 0, 0), V(0, 0, 0), V(2, 0, 0)), 0)
	T.near(N._point_line_dist(V(1, 3, 0), V(0, 0, 0), V(2, 0, 0)), 3)
end)

T.test("smooth_path drops collinear interior points, keeps endpoints", function()
	local pts = { V(0, 0, 0), V(1, 0, 0), V(2, 0, 0), V(3, 0, 0) }
	local out = N.smooth_path(pts)
	T.eq(#out, 2)
	T.eq(out[1].x, 0)
	T.eq(out[2].x, 3)
end)

T.test("smooth_path keeps genuine corners", function()
	local pts = { V(0, 0, 0), V(2, 0, 0), V(2, 2, 0) }
	local out = N.smooth_path(pts)
	T.eq(#out, 3) -- an L-bend: all three points are meaningful
end)

T.test("smooth_path never lengthens the route", function()
	local pts = { V(0, 0, 0), V(1, 0.2, 0), V(2, 0, 0), V(3, 0.1, 0), V(4, 0, 0) }
	local before = N.path_length(pts)
	local after = N.path_length(N.smooth_path(pts))
	T.truthy(after <= before + 1e-6, "smoothed length should not exceed original")
end)

T.test("smooth_path string-pulls with an all-clear line-of-sight", function()
	local pts = { V(0, 0, 0), V(1, 1, 0), V(2, 0.5, 0), V(3, 0, 0) }
	local out = N.smooth_path(pts, function() return true end)
	T.eq(#out, 2) -- clear LOS collapses to endpoints
end)

T.test("pick_route prefers the shortest safe route", function()
	local best = N.pick_route({
		{ reachable = true, length = 500, safe = true },
		{ reachable = true, length = 300, safe = true },
		{ reachable = true, length = 100, safe = false },
	})
	T.eq(best.length, 300) -- 100 is unsafe -> penalised
end)

T.test("pick_route falls back to unsafe when nothing safe is reachable", function()
	local best = N.pick_route({
		{ reachable = false, length = 100, safe = true },
		{ reachable = true, length = 800, safe = false },
	})
	T.eq(best.length, 800)
end)

T.test("pick_route ignores unreachable / infinite candidates", function()
	T.eq(N.pick_route({ { reachable = false, length = 1 }, { length = math.huge } }), nil)
end)

T.test("target_moved respects the threshold", function()
	T.falsy(N.target_moved(V(0, 0, 0), V(0, 0, 0), 300))
	T.falsy(N.target_moved(V(0, 0, 0), V(100, 0, 0), 300))
	T.truthy(N.target_moved(V(0, 0, 0), V(400, 0, 0), 300))
end)

T.test("_eval_stuck accumulates while stationary and resets on movement", function()
	local track = {}
	-- first sample establishes position, never stuck
	T.falsy(N._eval_stuck(track, V(0, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 }))
	-- stationary samples accumulate stuck_time
	T.falsy(N._eval_stuck(track, V(0, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 }))
	T.falsy(N._eval_stuck(track, V(1, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 }))
	local stuck = N._eval_stuck(track, V(1, 0, 0), 1.0, { sample_move = 60, stuck_time = 1.5 })
	T.truthy(stuck) -- accumulated 0.4 + 0.4 + 1.0 = 1.8s >= 1.5s threshold
	-- a real move resets the accumulator
	T.falsy(N._eval_stuck(track, V(500, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 }))
end)

T.test("_eval_stuck stores last_pos as a real Vector3, not a bare table", function()
	-- Regression: last_pos is fed back into the native mvector3.distance on the
	-- next sample and is also surfaced via recent_stuck_positions() into
	-- clear_path's mvector3.distance. The engine's native math requires Vector3
	-- userdata; a plain {x,y,z} table access-violates (CTD). The mock now enforces
	-- that contract, so a bare-table regression here fails instead of shipping.
	local track = {}
	N._eval_stuck(track, V(0, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 })
	T.truthy(mock.is_vec3(track.last_pos),
		"track.last_pos must be a Vector3 so mvector3.distance never receives a plain table")
	-- A second sample must not raise -- it passes last_pos into mvector3.distance.
	N._eval_stuck(track, V(10, 0, 0), 0.4, { sample_move = 60, stuck_time = 1.5 })
end)

T.test("navigation manager is registered", function()
	T.eq(ALB.registry:get("navigation"), N)
end)

--============================================================================
-- a bot that is deliberately holding is not a stuck bot
--============================================================================
-- Found in a live heist: three bots carrying bags with no reachable drop-off sat
-- in phase `await_dest` -- correct behaviour, and the loot layer says so. But
-- `job.dest` is left over from an earlier delivery and is never cleared, so the
-- stuck monitor believed each bot should be walking to that stale destination,
-- watched them not move, and issued a recovery every few seconds for nearly
-- three minutes. (The warning it emitted then crashed the text formatter, which
-- is fixed separately in logging/format.lua.)
--
-- Only two phases actually involve travelling under our orders.

T.test("a job in a travelling phase has a target", function()
	T.truthy(N._job_target({ phase = "pickup", bag_unit = { _alive = true,
		position = function() return _G.Vector3(1, 2, 3) end } }))
	T.truthy(N._job_target({ phase = "deliver", dest = { pos = _G.Vector3(4, 5, 6) } }))
end)

T.test("a job holding for a destination has no target, however stale its dest", function()
	-- The stale dest is the whole trap: it is truthy, so a naive check finds it.
	T.eq(N._job_target({ phase = "await_dest", dest = { pos = _G.Vector3(4, 5, 6) } }), nil)
end)

T.test("an unrecognised phase has no target rather than a stale one", function()
	T.eq(N._job_target({ phase = "securing", dest = { pos = _G.Vector3(4, 5, 6) } }), nil)
	T.eq(N._job_target({ dest = { pos = _G.Vector3(4, 5, 6) } }), nil)
end)

T.test("a holding bot is never monitored for being stuck", function()
	local reissued = 0
	ALB.jobs = { reissue_current = function() reissued = reissued + 1 end }
	local bot = { _alive = true, position = function() return _G.Vector3(0, 0, 0) end }
	local job = { phase = "await_dest", bot_key = "A", bot_unit = bot,
		dest = { pos = _G.Vector3(9000, 0, 0) } }
	N._track = {}
	for i = 1, 30 do N:_monitor(job, i, 1) end
	T.eq(reissued, 0, "holding still on purpose must never trigger a recovery")
end)
