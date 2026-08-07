-- Auto Loot Bots :: unit tests for the diagnostics metrics
--
-- Metrics answer the questions a log line cannot: not "what happened once" but
-- "how often, how long, and is it getting worse". They exist to make the
-- performance-spike and cache-thrash warnings possible, so the properties that
-- matter are that percentiles are honest, counters are bounded, and the whole
-- thing costs nothing when switched off.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")
mock.load("logging/metrics.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local M = ALB.log_metrics

local function configure(on)
	ALB.settings = ALB.settings or {}
	ALB.settings.log_level = L.INFO
	ALB.settings.log_subsystems = ""
	ALB.settings.log_metrics = on
	L:configure()
	M:reconfigure()
	M:reset()
end

--== counters ================================================================

T.test("a counter accumulates", function()
	configure(true)
	M:count("bags_seen", 3)
	M:count("bags_seen", 2)
	T.eq(M:get_count("bags_seen"), 5)
end)

T.test("a counter defaults to incrementing by one", function()
	configure(true)
	M:count("assignments")
	M:count("assignments")
	T.eq(M:get_count("assignments"), 2)
end)

T.test("an unknown counter reads as zero rather than nil", function()
	configure(true)
	T.eq(M:get_count("never_touched"), 0)
end)

--== cache hit/miss ratios ===================================================

T.test("hit rate is reported as a fraction of total lookups", function()
	configure(true)
	for _ = 1, 3 do M:cache_hit("nav") end
	M:cache_miss("nav")
	T.near(M:hit_rate("nav"), 0.75, 1e-9)
end)

T.test("hit rate on an untouched cache is zero, not a division by zero", function()
	configure(true)
	T.eq(M:hit_rate("never_used"), 0)
end)

T.test("caches are tracked independently", function()
	configure(true)
	M:cache_hit("nav")
	M:cache_miss("route")
	T.near(M:hit_rate("nav"), 1.0, 1e-9)
	T.near(M:hit_rate("route"), 0.0, 1e-9)
end)

--== timings =================================================================

T.test("a timing series reports its count, max and mean", function()
	configure(true)
	for _, ms in ipairs({ 10, 20, 30, 40 }) do M:observe("schedule", ms) end
	local s = M:summary("schedule")
	T.eq(s.n, 4)
	T.eq(s.max, 40)
	T.near(s.mean, 25, 1e-9)
end)

T.test("percentiles come from the observed values", function()
	configure(true)
	for i = 1, 100 do M:observe("tick", i) end
	local s = M:summary("tick")
	T.near(s.p50, 50, 1.5)
	T.near(s.p95, 95, 1.5)
end)

T.test("a single observation is its own median and maximum", function()
	configure(true)
	M:observe("solo", 7)
	local s = M:summary("solo")
	T.eq(s.n, 1)
	T.eq(s.max, 7)
	T.eq(s.p50, 7)
end)

T.test("an unobserved series summarises as empty rather than erroring", function()
	configure(true)
	local s = M:summary("nothing_here")
	T.eq(s.n, 0)
	T.eq(s.max, 0)
end)

T.test("a timing series is bounded so a long heist cannot grow it forever", function()
	configure(true)
	for i = 1, M.MAX_SAMPLES * 3 do M:observe("busy", i) end
	local s = M:summary("busy")
	T.truthy(s.n <= M.MAX_SAMPLES,
		"kept " .. s.n .. " samples, cap is " .. M.MAX_SAMPLES)
end)

T.test("the bounded series keeps the most recent values", function()
	configure(true)
	for i = 1, M.MAX_SAMPLES + 10 do M:observe("recent", i) end
	local s = M:summary("recent")
	T.eq(s.max, M.MAX_SAMPLES + 10, "the newest observation must still be represented")
end)

--== spike detection =========================================================

T.test("a duration far above the running mean is reported as a spike", function()
	configure(true)
	for _ = 1, 30 do M:observe("phase", 10) end
	T.falsy(M:is_spike("phase", 12), "a normal duration is not a spike")
	T.truthy(M:is_spike("phase", 10 * M.SPIKE_FACTOR + 1), "a large outlier is a spike")
end)

T.test("spike detection stays quiet until it has enough history to judge", function()
	configure(true)
	M:observe("young", 10)
	T.falsy(M:is_spike("young", 10000),
		"two samples are not enough history to call something anomalous")
end)

--== memory ==================================================================

T.test("a memory snapshot reports live kilobytes", function()
	configure(true)
	local kb = M:memory_kb()
	T.truthy(type(kb) == "number" and kb > 0, "got: " .. tostring(kb))
end)

--== reporting ===============================================================

T.test("the report names every tracked series and counter", function()
	configure(true)
	M:count("assignments", 4)
	M:observe("schedule", 12)
	M:cache_hit("nav")
	local text = M:report()
	T.truthy(text:find("assignments", 1, true), "got: " .. text)
	T.truthy(text:find("schedule", 1, true), "got: " .. text)
	T.truthy(text:find("nav", 1, true), "got: " .. text)
end)

T.test("the report is a single line so it does not flood the console", function()
	configure(true)
	M:count("a", 1)
	M:observe("b", 2)
	T.falsy(M:report():find("\n", 1, true))
end)

--== disabled ================================================================

T.test("nothing is recorded while metrics are switched off", function()
	configure(false)
	M:count("ignored", 5)
	M:observe("ignored", 100)
	M:cache_hit("ignored")
	T.eq(M:get_count("ignored"), 0)
	T.eq(M:summary("ignored").n, 0)
end)

T.test("metrics switch off when logging is off entirely", function()
	ALB.settings.log_metrics = true
	ALB.settings.log_level = L.OFF
	L:configure()
	M:reconfigure()
	T.falsy(M.enabled, "production mode must switch metrics off")
end)

T.test("reset clears every series and counter", function()
	configure(true)
	M:count("x", 1)
	M:observe("y", 1)
	M:cache_hit("z")
	M:reset()
	T.eq(M:get_count("x"), 0)
	T.eq(M:summary("y").n, 0)
	T.eq(M:hit_rate("z"), 0)
end)
