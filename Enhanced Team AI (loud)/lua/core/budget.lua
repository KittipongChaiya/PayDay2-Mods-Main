-- Enhanced Team AI (loud) :: performance budget and shed ladder
--
-- A tactical mod that costs six milliseconds on every assault wave is a mod
-- players report as a stutter, and no amount of good decisions makes up for it.
-- So the tick measures itself and gives work up in a fixed order as it gets
-- expensive:
--
--   level 0  everything
--   level 1  reuse the previous threat picture instead of re-perceiving
--   level 2  skip the commander too -- the last plan stands until it expires,
--            then bots fall back to vanilla priority
--   level 3  detach for the rest of the heist, announced once
--
-- Levels 0-2 are reversible: a bad thirty seconds during a heavy wave should not
-- cost the player the mod for the rest of the job. Level 3 is a ratchet, because
-- by then we have concluded we are the problem.

local ETAL = _G.EnhancedTeamAILoud
local L = ETAL.log
local E = ETAL.events

local B = {}

B.WINDOW = 40        -- rolling samples, ~10 s at the default tick interval
B.DETACH_TICKS = 20  -- consecutive ticks past the hard multiple before detaching

B.SHED_MULTIPLE = 1.0    -- level 1 at or above this multiple of the budget
B.SKIP_MULTIPLE = 1.5    -- level 2
B.DETACH_MULTIPLE = 2.0  -- counts toward level 3

B.now = os.clock

B._samples = {}
B._head = 0
B._n = 0
B._sum = 0
B._tick_start = nil
B._over_streak = 0
B._detached = false

local function budget_seconds()
	local config = ETAL.config
	local ms = config and config:get("budget_ms") or 1
	return ms / 1000
end

function B:reset()
	self._samples, self._head, self._n, self._sum = {}, 0, 0, 0
	self._tick_start = nil
	self._over_streak = 0
	self._detached = false
end

function B:begin_tick()
	self._tick_start = self.now()
end

function B:end_tick()
	local start = self._tick_start
	if not start then return end
	self._tick_start = nil

	local elapsed = self.now() - start
	if elapsed < 0 then elapsed = 0 end

	local cap = self.WINDOW
	self._head = self._head % cap + 1
	if self._n < cap then
		self._n = self._n + 1
	else
		self._sum = self._sum - (self._samples[self._head] or 0)
	end
	self._samples[self._head] = elapsed
	self._sum = self._sum + elapsed

	self:_update_streak()
	return elapsed
end

function B:_update_streak()
	if self._detached then return end

	if self:mean() > budget_seconds() * self.DETACH_MULTIPLE then
		self._over_streak = self._over_streak + 1
		if self._over_streak >= self.DETACH_TICKS then
			self._detached = true
			if L then
				L:warn(L.SUB.budget, "detaching: %.2f ms per tick against a %.2f ms budget",
					self:mean_ms(), budget_seconds() * 1000)
			end
			if E then E:publish("budget_detached", self:mean_ms()) end
		end
	else
		self._over_streak = 0
	end
end

function B:mean()
	if self._n == 0 then return 0 end
	return self._sum / self._n
end

function B:mean_ms()
	return self:mean() * 1000
end

function B:detached()
	return self._detached
end

function B:level()
	if self._detached then return 3 end
	local mean, cap = self:mean(), budget_seconds()
	if mean > cap * self.SKIP_MULTIPLE then return 2 end
	if mean > cap * self.SHED_MULTIPLE then return 1 end
	return 0
end

-- Stages, cheapest to give up first.
-- Each stage names the highest shed level at which it still runs. Both entries
-- have a call site in controller.lua; a stage nobody asks about would be a
-- documented ladder rung that does nothing.
local STAGE_MAX_LEVEL = {
	threats = 0,
	command = 1,
}

function B:should_run(stage)
	if self._detached then return false end
	local ceiling = STAGE_MAX_LEVEL[stage]
	if not ceiling then return true end
	return self:level() <= ceiling
end

function B:report()
	return {
		mean_ms = self:mean_ms(),
		level = self:level(),
		detached = self._detached,
		samples = self._n,
	}
end

if ETAL then ETAL.budget = B end

return B
