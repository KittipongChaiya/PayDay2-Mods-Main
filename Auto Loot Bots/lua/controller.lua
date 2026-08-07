-- Auto Loot Bots :: controller (the throttled, host-only orchestrator)
--
-- Runs from GameSetup:update. The heavy scan is throttled to scan_interval; each
-- scan runs the phases in order, wrapped by the profiler:
--   1 reconcile  prune/repair jobs, relay reservations, cache
--   2 priorities suspend loot jobs that should yield (revive)
--   3 discover   refresh the live drop-off list
--   4 resume     drive carrying bots (relay if enabled, else direct delivery)
--   5 schedule   score & assign free bots to the best available bags
-- The debug overlay draws every frame (cheap) so it stays smooth.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger
local util = ALB.util
local nav = ALB.nav
local bots = ALB.bots

ALB.controller = ALB.controller or {}
local ctrl = ALB.controller
ctrl._next_scan = ctrl._next_scan or 0
ctrl._dests = ctrl._dests or {}

function ctrl:should_run()
	local s = ALB.settings
	if not s.enabled then return false end
	if not Network:is_server() then return false end            -- host-authoritative
	if not managers.groupai or not managers.groupai:state() then return false end
	if not nav.ready() then return false end
	return ALB:is_enabled_for_mode()
end

function ctrl:update(t, dt)
	-- v4.1: count the frame before the gate. PAYDAY 2 exposes no frame number, so
	-- this counter is the only ordering a log record has -- and records emitted
	-- while the mod is idle (a failed host check, a menu) still need to be ordered
	-- against the ones emitted while it runs.
	if ALB.log_context then ALB.log_context:on_frame() end

	if not self:should_run() then
		if self._active then self:_deactivate() end
		return
	end
	if not self._active then self:_activate() end

	-- Overlay draws unthrottled for a stable picture.
	if ALB.settings.debug_overlay then
		ALB.debug:draw()
		if ALB.registry then ALB.registry:debug_draw() end
	end

	-- v3: deliver events queued by vanilla hooks since the last frame, then give
	-- managers a cheap per-frame pass. Both are near-free while idle (empty queue
	-- / empty registry) and keep the system event-driven between heavy scans.
	if ALB.events then ALB.events:pump() end
	if ALB.registry then ALB.registry:frame(t, dt) end

	if t < (self._next_scan or 0) then return end
	self._next_scan = t + (ALB.settings.scan_interval or 0.4)
	util.try(function() self:tick(t) end, "controller tick")
	ALB.profiler:maybe_report(t)
end

-- v3: first active frame -- install vanilla event hooks now that all game
-- classes are guaranteed loaded, and start the managers. Idempotent per session.
function ctrl:_activate()
	self._active = true
	self._next_scan = 0
	if ALB.hooks and ALB.hooks.install then ALB.hooks:install() end
	-- v4: feature-detect the native APIs the optional modules need (now that all
	-- game classes are loaded) and start each heist with a clean blackboard.
	if ALB.capabilities then ALB.capabilities:detect() end
	-- v5.7: look for other AI mods now that everything which is going to load has
	-- loaded. This only informs -- delegation requires a provider to register.
	if ALB.provider_detect then ALB.provider_detect:run() end
	if ALB.blackboard then ALB.blackboard:reset() end
	-- v5: seed the mod's own generator for this heist. Deriving the seed from the
	-- level id (rather than a clock) is what makes a run reproducible: the same
	-- heist replays with the same bot personas and the same timing, so a flight
	-- recorder dump can actually be re-read. The seed is logged for exactly that.
	if ALB.rng then
		local level = "unknown"
		pcall(function()
			local g = rawget(_G, "Global")
			local id = g and g.game_settings and g.game_settings.level_id
			if id then level = tostring(id) end
		end)
		local seed = ALB.rng:seed_from(level)
		L:info(L.SUB.rng, nil, "seeded for '%s' (seed %d)", level, seed)
	end
	if ALB.registry then ALB.registry:start() end
	if ALB.events then ALB.events:emit("heist_active", {}) end
	L:info(L.SUB.controller, nil, "active: host=%s mode=%s",
		tostring(Network and Network:is_server()), tostring(ALB.log_context and ALB.log_context:mission()))
end

-- v3: the mod deactivated (heist ended, disabled, or wrong mode). Stop managers
-- and drop any pending events so nothing leaks into the next session. Vanilla
-- PostHooks stay installed (they are session-global and only queue events).
function ctrl:_deactivate()
	self._active = false
	if ALB.registry then ALB.registry:stop() end
	-- v4: drop claims and cached capability results so nothing leaks into the next
	-- session (registrations persist; only detection results are cleared).
	if ALB.blackboard then ALB.blackboard:reset() end
	if ALB.capabilities then ALB.capabilities:reset() end
	-- v5.7: drop every suspension token. `reset` rather than `release_all` because
	-- the heist is over -- there is nothing left to resume into, and firing resume
	-- events at a torn-down world would only give listeners a stale picture.
	if ALB.suspension then ALB.suspension:reset() end
	if ALB.provider_detect then ALB.provider_detect:reset() end
	-- v5: drop the heist seed and every per-bot stream, so the next session
	-- re-derives its personas rather than inheriting this one's.
	if ALB.rng then ALB.rng:reset() end
	if ALB.events then
		ALB.events:clear_queue()
		ALB.events:emit("heist_inactive", {})
	end
	L:info(L.SUB.controller, nil, "inactive: %d job(s) were live", ALB.jobs and ALB.jobs:_count() or 0)
	-- v4.1: the file sinks buffer, so a heist that ends without a flush would lose
	-- its tail -- which is precisely the part someone reporting a bug needs. The
	-- flight recorder is kept: the dump commands still work between heists.
	if ALB.log_sinks then ALB.log_sinks:flush() end
	if ALB.log_context then ALB.log_context:on_heist_end() end
end

function ctrl:tick(t)
	local prof = ALB.profiler
	-- v4.1: one scan = one tick, and the ambient log context is rebuilt here so
	-- every record emitted during this scan shares one resolved mission state
	-- rather than each one re-querying the managers.
	if ALB.log_context then
		ALB.log_context:on_tick()
		ALB.log_context:refresh()
	end
	nav.begin_tick()
	prof:measure("reconcile", function()
		ALB.jobs:reconcile()
		ALB.relay:reconcile()
		nav.prune()
	end)
	prof:measure("priorities", function() ALB.priorities:apply() end)
	self._dests = prof:measure("discover", function()
		-- v3: mission analysis wraps discovery (classification, escape state,
		-- change events, cheap caching); falls back to raw v2 discovery if the
		-- manager is somehow absent so the loot flow never depends on it.
		if ALB.mission_analysis then return ALB.mission_analysis:discover(t) end
		return ALB.destinations.find_all()
	end)
	prof:measure("resume", function() self:resume_carriers() end)
	prof:measure("schedule", function()
		-- v3: the predictive, globally-optimal planner when present; the proven
		-- v2 greedy scheduler otherwise (and as the planner's own fallback).
		if ALB.task_scheduler then return ALB.task_scheduler:run(self._dests) end
		return ALB.scheduler:run(self._dests)
	end)
	-- v3: drive registered managers after the v2 phases. Empty until later phases
	-- register managers, so Phase 0 keeps the tick byte-for-byte equivalent.
	if ALB.registry then ALB.registry:tick(t) end
end

-- Best current drop-off for a bag position. Route-aware when a segment is given
-- (used mid-delivery); straight-line otherwise. Uses the per-tick cache.
function ctrl:destination_for(pos, from_seg)
	local list = self._dests
	if not list or #list == 0 then
		list = ALB.destinations.find_all()
		self._dests = list
	end
	if from_seg then
		return ALB.destinations.best_for(pos, from_seg, list)
	end
	return ALB.destinations.nearest(pos, list)
end

function ctrl:resume_carriers()
	local SUS = ALB.suspension
	for _, bot in ipairs(bots.carrying_bots()) do
		-- v5.7: a suspended carrier is left entirely alone -- not re-pointed, not
		-- re-routed, not staged. The bag stays linked and the job stays live, so
		-- when the suspension lifts this loop picks the haul up exactly where it
		-- was. Checked here rather than only inside _ensure_delivering because the
		-- delivery and relay layers run before that function's own gate.
		local skip = false
		if SUS and SUS.is_suspended then
			local ok, yes = pcall(function() return SUS:is_suspended(bot:key()) end)
			skip = (ok and yes) and true or false
		end
		if not skip then
			util.try(function() self:_ensure_delivering(bot) end, "resume carrier")
		end
	end
end

function ctrl:_ensure_delivering(bot)
	if bots.is_player_commanded(bot) or bots.is_incapacitated(bot) then return end
	local carried = bots.carried_bag(bot)
	if not carried then return end
	local job = ALB.jobs.by_bot[bot:key()] or ALB.jobs:adopt(bot, carried)
	if not job then return end

	-- Relay handling (opt-in). An active relay drives itself; otherwise consider
	-- starting one -- if it does, it takes over this carrier.
	if job.relay then
		ALB.relay:update(job)
		return
	end
	if ALB.settings.enable_relay and ALB.relay:maybe_start(job) then
		return
	end

	-- v3: moving-target tracking, redistribution and opt-in staging.
	if ALB.delivery and ALB.delivery:maybe_adjust(bot, job) then return end

	-- Already heading to a valid drop-off: leave it alone.
	local obj = bots.current_objective(bot)
	if obj and obj.alb_job and obj.alb_phase == "deliver" then return end
	-- Interrupted (reverted to follow) or awaiting a destination: (re)issue.
	if bots.can_resume(bot) then
		ALB.jobs:_issue_deliver(job)
	end
end
