-- Auto Loot Bots :: diagnostics metrics
--
-- Logs say what happened once. Metrics say how often, how long, and whether it is
-- getting worse -- which is what actually diagnoses a stutter or a cache that has
-- stopped helping. Three kinds:
--
--   counters   monotonic tallies (bags seen, assignments made, recoveries fired)
--   ratios     cache hit rates, from paired hit/miss counters
--   timings    bounded sample series with mean / p50 / p95 / max, plus the spike
--              test the watchdog uses to flag a phase that suddenly got slow
--
-- Two constraints shape the implementation:
--
--   BOUNDED. A heist runs for tens of minutes at several scans a second. An
--   unbounded sample list would be a slow memory leak, so each series is a
--   circular buffer of the most recent MAX_SAMPLES values. Percentiles are
--   therefore over a recent window, which is what you want anyway -- a p95 diluted
--   by twenty minutes of history hides the spike that started a minute ago.
--
--   OFF BY DEFAULT. Recording costs an insert and, for percentiles, a sort at read
--   time. That is cheap but not free, so `log_metrics` gates it and every entry
--   point returns immediately when disabled.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.log_metrics = ALB.log_metrics or {}
local M = ALB.log_metrics

-- Recent observations retained per series. ~2 minutes of scans at the default
-- 0.4s interval, which is enough to characterise a phase without the table ever
-- becoming interesting in memory terms.
M.MAX_SAMPLES = 256

-- A duration this many times the running mean is anomalous. Generous: game frames
-- vary a lot, and a warning that cries wolf gets ignored.
M.SPIKE_FACTOR = 8

-- Samples needed before spike detection will judge anything. Below this the mean
-- is not a meaningful baseline.
M.MIN_SPIKE_SAMPLES = 10

M.enabled = false
M._counts = M._counts or {}
M._series = M._series or {}   -- name -> { values = {}, n =, w =, sum =, max = }
M._caches = M._caches or {}   -- name -> { hits =, misses = }

--============================================================================
-- lifecycle
--============================================================================
function M:reconfigure()
	local s = ALB.settings or {}
	self.enabled = (L.enabled and s.log_metrics) and true or false
end

function M:reset()
	self._counts = {}
	self._series = {}
	self._caches = {}
end

--============================================================================
-- counters
--============================================================================
function M:count(name, by)
	if not self.enabled then return end
	self._counts[name] = (self._counts[name] or 0) + (by or 1)
end

function M:get_count(name) return self._counts[name] or 0 end

--============================================================================
-- cache ratios
--============================================================================
local function cache_for(self, name)
	local c = self._caches[name]
	if not c then
		c = { hits = 0, misses = 0 }
		self._caches[name] = c
	end
	return c
end

function M:cache_hit(name)
	if not self.enabled then return end
	cache_for(self, name).hits = cache_for(self, name).hits + 1
end

function M:cache_miss(name)
	if not self.enabled then return end
	cache_for(self, name).misses = cache_for(self, name).misses + 1
end

-- Fraction of lookups served from cache, 0 when nothing has been looked up. A
-- rate that collapses mid-heist means the cache TTL no longer matches how fast
-- the world is changing.
function M:hit_rate(name)
	local c = self._caches[name]
	if not c then return 0 end
	local total = c.hits + c.misses
	if total == 0 then return 0 end
	return c.hits / total
end

--============================================================================
-- timings
--============================================================================
local function series_for(self, name)
	local s = self._series[name]
	if not s then
		s = { values = {}, n = 0, w = 0, sum = 0, max = 0 }
		self._series[name] = s
	end
	return s
end

-- Record one observation. The circular buffer keeps the most recent MAX_SAMPLES;
-- `sum` and `max` are maintained over the retained window so the mean does not
-- drift away from what the percentiles describe.
function M:observe(name, value)
	if not self.enabled then return end
	if type(value) ~= "number" then return end
	local s = series_for(self, name)
	local slot = (s.w % self.MAX_SAMPLES) + 1
	local evicted = s.values[slot]
	s.values[slot] = value
	s.w = s.w + 1
	if evicted then
		s.sum = s.sum - evicted
	else
		s.n = s.n + 1
	end
	s.sum = s.sum + value
	if value > s.max then s.max = value end
	-- The evicted value may have been the maximum; recompute rather than let a
	-- long-gone spike keep inflating the reported max forever.
	if evicted and evicted >= s.max then
		local m = 0
		for i = 1, s.n do
			local v = s.values[i]
			if v and v > m then m = v end
		end
		s.max = m
	end
end

-- n / mean / p50 / p95 / max over the retained window. Sorting a copy keeps the
-- circular buffer's ordering intact; at 256 samples this is trivial and only
-- happens when something actually asks for a summary.
function M:summary(name)
	local s = self._series[name]
	if not s or s.n == 0 then
		return { n = 0, mean = 0, p50 = 0, p95 = 0, max = 0 }
	end
	local sorted = {}
	for i = 1, s.n do sorted[i] = s.values[i] end
	table.sort(sorted)
	local function pct(p)
		local idx = math.ceil((p / 100) * #sorted)
		if idx < 1 then idx = 1 end
		if idx > #sorted then idx = #sorted end
		return sorted[idx]
	end
	return {
		n = s.n,
		mean = s.sum / s.n,
		p50 = pct(50),
		p95 = pct(95),
		max = s.max,
	}
end

-- Is `value` anomalous for this series? Stays quiet until there is enough history
-- for the mean to mean anything, so a cold start never produces a spike warning.
function M:is_spike(name, value)
	local s = self._series[name]
	if not s or s.n < self.MIN_SPIKE_SAMPLES then return false end
	local mean = s.sum / s.n
	if mean <= 0 then return false end
	return value > mean * self.SPIKE_FACTOR
end

--============================================================================
-- memory
--============================================================================
-- Live Lua heap in kilobytes. collectgarbage("count") only reads the allocator's
-- running total -- it does not collect -- so this is safe to call on an interval.
function M:memory_kb()
	local ok, kb = pcall(collectgarbage, "count")
	return (ok and type(kb) == "number") and kb or 0
end

--============================================================================
-- reporting
--============================================================================
-- One line, because it goes to the console alongside everything else. Sorted so
-- consecutive reports line up and a changing number is easy to spot.
function M:report()
	local parts = {}

	local names = {}
	for name in pairs(self._counts) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		parts[#parts + 1] = string.format("%s=%d", name, self._counts[name])
	end

	names = {}
	for name in pairs(self._series) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		local s = self:summary(name)
		parts[#parts + 1] = string.format("%s[n=%d p50=%.1f p95=%.1f max=%.1f]",
			name, s.n, s.p50, s.p95, s.max)
	end

	names = {}
	for name in pairs(self._caches) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		parts[#parts + 1] = string.format("%s-cache=%.0f%%", name, self:hit_rate(name) * 100)
	end

	parts[#parts + 1] = string.format("mem=%.0fkb", self:memory_kb())
	return table.concat(parts, " ")
end

M:reconfigure()
