-- core/budget.lua -- the per-tick cost ceiling and the shed ladder.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	local C = mock.load("core/config.lua")
	local B = mock.load("core/budget.lua")
	-- Injected clock: os.clock resolution is far too coarse to test a 1 ms budget.
	local now = 0
	B.now = function() return now end
	local function advance(ms) now = now + ms / 1000 end
	return B, C, advance
end

-- Record `count` ticks that each cost `ms`.
local function spend(B, advance, ms, count)
	for _ = 1, count do
		B:begin_tick()
		advance(ms)
		B:end_tick()
	end
end

T.test("a fresh budget is at full capability", function()
	local B = fresh()
	T.eq(B:level(), 0)
	T.truthy(B:should_run("threats"))
	T.truthy(B:should_run("command"))
	T.falsy(B:detached())
end)

T.test("cheap ticks keep the level at zero", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 0.2, B.WINDOW * 2)
	T.eq(B:level(), 0)
end)

T.test("exceeding the budget sheds perception first", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 1.2, B.WINDOW)
	T.eq(B:level(), 1)
	T.falsy(B:should_run("threats"), "re-perceiving every bot's contacts is the costly half")
	T.truthy(B:should_run("command"), "the commander still runs on the cached picture")
end)

T.test("sustained overrun sheds the commander as well", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 1.7, B.WINDOW)
	T.eq(B:level(), 2)
	T.falsy(B:should_run("command"), "bots fall back to vanilla priority")
	T.falsy(B:detached(), "but the mod is still attached")
end)

T.test("severe sustained overrun detaches the mod entirely", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 3, B.WINDOW + B.DETACH_TICKS)
	T.eq(B:level(), 3)
	T.truthy(B:detached(), "a mod that costs this much must get out of the way")
end)

T.test("a single expensive tick does not detach the mod", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 0.1, B.WINDOW)
	spend(B, advance, C:get("budget_ms") * 40, 1)
	T.falsy(B:detached(), "one loading-stutter frame is not a performance problem")
end)

T.test("the level recovers when the cost comes back down", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 1.7, B.WINDOW)
	T.eq(B:level(), 2)
	spend(B, advance, C:get("budget_ms") * 0.1, B.WINDOW)
	T.eq(B:level(), 0, "the ladder is not a ratchet")
end)

T.test("detachment is a ratchet -- it does not undo itself", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 3, B.WINDOW + B.DETACH_TICKS)
	spend(B, advance, 0, B.WINDOW * 2)
	T.truthy(B:detached(), "once we have decided we are too expensive, we stay out for the heist")
end)

T.test("detaching is announced once", function()
	local B, C, advance = fresh()
	local ns = _G.EnhancedTeamAILoud
	local hits = 0
	ns.events:subscribe("budget_detached", "test", function() hits = hits + 1 end)
	spend(B, advance, C:get("budget_ms") * 3, (B.WINDOW + B.DETACH_TICKS) * 3)
	T.eq(hits, 1, "a detached mod must not keep announcing it")
end)

T.test("reset returns a detached budget to full capability", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 3, B.WINDOW + B.DETACH_TICKS)
	B:reset()
	T.eq(B:level(), 0)
	T.falsy(B:detached(), "a new heist starts with a clean slate")
end)

T.test("end_tick without begin_tick is ignored rather than poisoning the average", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 0.1, B.WINDOW)
	local before = B:mean_ms()
	B:end_tick()
	T.near(B:mean_ms(), before, 1e-9, "an unmatched end_tick must not record anything")
end)

T.test("mean_ms reports the rolling average in milliseconds", function()
	local B, _, advance = fresh()
	spend(B, advance, 2, B.WINDOW)
	T.near(B:mean_ms(), 2, 1e-6)
end)

T.test("the window is bounded, so an old spike ages out", function()
	local B, C, advance = fresh()
	spend(B, advance, C:get("budget_ms") * 10, 5)
	spend(B, advance, 0, B.WINDOW)
	T.near(B:mean_ms(), 0, 1e-6, "samples older than the window must not linger")
end)
