-- Auto Loot Bots :: derived-warning watchdog
--
-- Turns state that is *wrong* into a warning, instead of waiting for a player to
-- notice their bots standing around doing nothing. It watches for:
--
--   duplicate reservations   two bots sent after one bag
--   invalid states           a job in a phase the state machine never produces
--   claim leaks              a blackboard resource nobody can ever claim again
--   deadlocks                a job frozen in one phase well past any normal duration
--   excessive retries        a bag being re-delivered far more than the cap allows
--   unknown settings         a stale save file or another mod writing into ours
--
-- Two properties make it usable rather than annoying:
--
--   ONE WARNING PER CONDITION. These checks run on an interval; a condition that
--   persists for a minute must produce one line, not sixty. Each distinct problem
--   string is remembered, and only a *new* problem is reported. When a problem
--   clears it is forgotten, so a genuine recurrence is reported again.
--
--   IT COSTS NOTHING WHEN OFF. It is a registered manager, so setting `enabled`
--   false makes the registry skip it entirely -- no tick, no checks. Production
--   mode (log_level OFF) and the `log_watchdog` setting both do that.
--
-- The invariants themselves live in logging/invariants.lua, shared with the
-- in-game self-test so the two can never disagree about what "consistent" means.

local ALB = _G.AutoLootBots
local L = ALB.logger
local INV = ALB.log_invariants

ALB.watchdog = ALB.watchdog or (ALB.Manager and ALB.Manager.new("watchdog")) or { name = "watchdog" }
local W = ALB.watchdog

-- Seconds between sweeps. The checks walk the job and reservation tables, which
-- are small (a handful of bots), but there is no reason to do it every scan --
-- the conditions it looks for persist for seconds, not milliseconds.
W.INTERVAL = 1.0

-- A job that has not changed phase in this long is not progressing. Well above
-- the task timeout (30s) and any normal pickup or delivery, so a slow haul across
-- a large map is never mistaken for a deadlock.
W.DEADLOCK_SECONDS = 45

-- Delivery attempts beyond which a bag is being retried pathologically. The loot
-- flow gives up on its own at max_deliver_retries; exceeding that means something
-- is re-creating the job, which the cap alone will not surface.
W.RETRY_FACTOR = 2

-- Job phases in which a bot is deliberately holding rather than making progress,
-- so the deadlock timer does not apply. `await_dest` means "carrying a bag with
-- nowhere reachable to put it" -- a correct state that can legitimately last as
-- long as the mission takes to open a drop-off.
W.HOLDING_PHASES = { await_dest = true }

W._seen = W._seen or {}       -- problem string -> true, for one-shot reporting
W._phase_since = W._phase_since or {}  -- bot key -> { phase =, since = }
W._next_check = W._next_check or 0

--============================================================================
-- reporting
--============================================================================
-- Report `problem` if it is new. Returns true when something was actually logged,
-- which is what keeps a persistent condition from producing a line per sweep.
local function report(problem, current)
	current[problem] = true
	if W._seen[problem] then return false end
	W._seen[problem] = true
	L:warn(L.SUB.watchdog, nil, "%s", problem)
	return true
end

-- Forget problems that no longer hold, so a condition that genuinely recurs is
-- reported again rather than being suppressed forever by the first occurrence.
local function forget_cleared(current)
	for problem in pairs(W._seen) do
		if not current[problem] then W._seen[problem] = nil end
	end
end

--============================================================================
-- detectors that need history
--============================================================================
-- The invariant checks are stateless -- they look at a snapshot. Deadlock and
-- retry detection need to know how long something has been true, which is what
-- these track between sweeps.
local function check_progress(now, current)
	local J = ALB.jobs
	if not J or not J.by_bot then return end

	local live = {}
	for bot_key, job in pairs(J.by_bot) do
		live[bot_key] = true
		local tracked = W._phase_since[bot_key]
		if not tracked or tracked.phase ~= job.phase then
			-- New job, or real progress: (re)start the clock.
			W._phase_since[bot_key] = { phase = job.phase, since = now }
		elseif W.HOLDING_PHASES[job.phase] then
			-- Deliberately not progressing. A deadlock means "should be moving and
			-- is not"; a bot holding a bag because the mission currently offers no
			-- reachable drop-off is doing the right thing, and the loot layer
			-- already says so in its own words. Reporting it as a deadlock was
			-- observed firing for three minutes of entirely correct behaviour, and
			-- a warning that cries wolf during correct behaviour teaches the reader
			-- to ignore warnings.
		elseif now - tracked.since > W.DEADLOCK_SECONDS then
			report(string.format(
				"deadlock: bot %s has been in phase '%s' for %ds (bag %s, task %s)",
				tostring(bot_key), tostring(job.phase), math.floor(now - tracked.since),
				tostring(job.bag_key), tostring(job.id)), current)
		end

		local attempts = job.deliver_attempts or 0
		local cap = ((ALB.C and ALB.C.max_deliver_retries) or 12) * W.RETRY_FACTOR
		if attempts > cap then
			report(string.format(
				"excessive retries: bag %s has been re-delivered %d times (cap is %d)",
				tostring(job.bag_key), attempts, cap), current)
		end
	end

	-- Drop history for bots whose job ended, so the table cannot grow across a
	-- long session.
	for bot_key in pairs(W._phase_since) do
		if not live[bot_key] then W._phase_since[bot_key] = nil end
	end
end

--============================================================================
-- manager lifecycle
--============================================================================
function W:reset()
	self._seen = {}
	self._phase_since = {}
	self._next_check = 0
	self:reconfigure()
end

-- Follow the settings. Called at load, from config.lua on every settings change,
-- and on heist start.
function W:reconfigure()
	local s = ALB.settings or {}
	self.enabled = (L.enabled and s.log_watchdog) and true or false
end

function W:on_start()
	self:reset()
end

function W:on_stop()
	self._seen = {}
	self._phase_since = {}
end

function W:tick(t)
	if not self.enabled then return end
	t = t or 0
	if t < self._next_check then return end
	self._next_check = t + self.INTERVAL

	local current = {}

	local results = INV.check_all()
	for _, problems in pairs(results) do
		for _, problem in ipairs(problems) do report(problem, current) end
	end

	check_progress(t, current)
	forget_cleared(current)
end

-- A snapshot of what the watchdog currently considers broken. Used by the debug
-- commands so a dump shows outstanding problems alongside the rest of the state.
function W:active_problems()
	local out = {}
	for problem in pairs(self._seen) do out[#out + 1] = problem end
	table.sort(out)
	return out
end

W:reconfigure()

if ALB.registry then ALB.registry:register(W) end
