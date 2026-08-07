-- Auto Loot Bots :: diagnostics (profiler + debug overlay)
--
-- profiler  wraps each controller phase to record avg / max duration and logs a
--           periodic summary. Zero overhead when disabled (measure() short-circuits).
-- debug     optional in-world overlay drawing each active bot -> its target, so
--           you can watch the scheduler's decisions live. Host screen only.

local ALB = _G.AutoLootBots
local util = ALB.util

--============================================================================
-- profiler
--============================================================================
ALB.profiler = ALB.profiler or { _acc = {}, _next_report = 0 }
local Prof = ALB.profiler

local function hires()
	if os and os.clock then
		local ok, v = pcall(os.clock)
		if ok then return v end
	end
	return TimerManager:game():time()
end

-- Time fn under a phase label; returns fn's result. No-op when disabled.
function Prof:measure(phase, fn)
	if not ALB.settings.enable_profiler then return fn() end
	local t0 = hires()
	local r = fn()
	local dt = hires() - t0
	local a = self._acc[phase]
	if not a then
		a = { sum = 0, n = 0, max = 0 }
		self._acc[phase] = a
	end
	a.sum = a.sum + dt
	a.n = a.n + 1
	if dt > a.max then a.max = dt end
	-- v4.1: feed the same sample into the metrics series so percentiles and spike
	-- detection see every profiled phase without a second measurement point. The
	-- spike check runs before the observation, so a spike is judged against the
	-- history that preceded it rather than against itself.
	local Mx = ALB.log_metrics
	if Mx and Mx.enabled then
		local ms = dt * 1000
		if Mx:is_spike(phase, ms) then
			local Lg = ALB.logger
			Lg:warn(Lg.SUB.perf, nil, "performance spike: phase '%s' took %.1fms (mean %.1fms)",
				phase, ms, Mx:summary(phase).mean)
		end
		Mx:observe(phase, ms)
	end
	return r
end

function Prof:maybe_report(t)
	if not ALB.settings.enable_profiler then return end
	if t < self._next_report then return end
	self._next_report = t + ALB.C.profiler_report_interval
	local parts = {}
	for phase, a in pairs(self._acc) do
		if a.n > 0 then
			parts[#parts + 1] = string.format("%s avg=%.2fms max=%.2fms n=%d",
				phase, (a.sum / a.n) * 1000, a.max * 1000, a.n)
		end
	end
	self._acc = {}
	if #parts > 0 then
		ALB.logger:info(ALB.logger.SUB.perf, nil, "%s", table.concat(parts, " | "))
	end
end

--============================================================================
-- debug overlay
--============================================================================
ALB.debug = ALB.debug or {}
local Dbg = ALB.debug

local UP = Vector3(0, 0, 50)

function Dbg:draw()
	if not ALB.settings.debug_overlay then return end
	util.try(function() Dbg:_draw() end, "debug overlay")
end

function Dbg:_draw()
	if not _G.Draw then return end
	for _, job in pairs(ALB.jobs.by_bot) do
		local bot = job.bot_unit
		if util.is_alive(bot) then
			local from = bot:position()
			local target, color
			if job.phase == "pickup" then
				target = util.is_alive(job.bag_unit) and job.bag_unit:position() or nil
				color = Color(1, 1, 0.2)                                  -- yellow: fetching
			elseif job.relay then
				local B = job.relay.receiver
				target = util.is_alive(B) and B:position() or nil
				color = Color(0.2, 0.6, 1)                               -- blue: relaying
			else
				target = job.dest and job.dest.pos or nil
				color = Color(0.2, 1, 0.3)                               -- green: delivering
			end
			if target then
				local brush = Draw:brush(color)
				brush:cylinder(from + UP, target + UP, 4)
				brush:sphere(target, 12)
			end
		end
	end
end
