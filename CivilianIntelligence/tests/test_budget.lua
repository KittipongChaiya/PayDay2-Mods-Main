-- Civilian Intelligence :: the performance budget
--
-- The mod's per-event cost is tiny, but the number of events in one frame is not
-- bounded by anything the mod controls: a single explosion alerts every civilian in
-- earshot at once, and a busy heist can do that repeatedly.
--
-- So there is a ceiling. Above it the layer degrades to pass-through -- pure vanilla
-- -- for the rest of that frame. The important property is that it degrades rather
-- than queues: work deferred to the next frame would just move the spike.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("core/budget.lua")
local B = CI.budget

T.test("a fresh budget allows work", function()
	B.reset(4)
	T.truthy(B.take(1.0), "the first event is allowed")
end)

T.test("work is allowed up to the ceiling and refused after it", function()
	B.reset(3)
	T.truthy(B.take(1.0), "event 1")
	T.truthy(B.take(1.0), "event 2")
	T.truthy(B.take(1.0), "event 3")
	T.falsy(B.take(1.0), "event 4 is over budget")
	T.falsy(B.take(1.0), "and so is everything after it this frame")
end)

T.test("the next frame starts with a full budget", function()
	B.reset(2)
	B.take(1.0)
	B.take(1.0)
	T.falsy(B.take(1.0), "the frame is exhausted")
	T.truthy(B.take(1.05), "a new frame is a clean slate")
	T.truthy(B.take(1.05), "with the whole ceiling available again")
	T.falsy(B.take(1.05), "and the same ceiling")
end)

T.test("spending is reported for diagnostics", function()
	B.reset(10)
	B.take(2.0)
	B.take(2.0)
	T.eq(B.spent(), 2, "two events were processed this frame")
	B.take(2.5)
	T.eq(B.spent(), 1, "and the count follows the frame")
end)

T.test("overruns are counted so a player can be told the budget is too tight", function()
	B.reset(1)
	T.eq(B.overruns(), 0, "nothing has overrun yet")
	B.take(1.0)
	B.take(1.0)
	B.take(1.0)
	T.eq(B.overruns(), 1, "one frame overran, however many events it refused")
	B.take(2.0)
	B.take(2.0)
	T.eq(B.overruns(), 2, "a second frame overran too")
end)

T.test("a ceiling below one is refused -- a budget of zero would disable the mod", function()
	B.reset(0)
	T.truthy(B.take(1.0), "at least one event per frame is always allowed")
	B.reset(-5)
	T.truthy(B.take(2.0), "however the ceiling was set")
	B.reset(0 / 0)
	T.truthy(B.take(3.0), "and whatever it was set to")
end)

T.test("time going backwards is treated as a new frame, not an exhausted one", function()
	-- A host rejoin or a paused timer must not leave the mod permanently over
	-- budget, which would silently disable it for the rest of the heist.
	B.reset(1)
	B.take(100.0)
	T.falsy(B.take(100.0), "the frame is spent")
	T.truthy(B.take(50.0), "an earlier time is a different frame, so work resumes")
end)

T.test("an unusable time never wedges the budget shut", function()
	B.reset(2)
	T.truthy(B.take(0 / 0), "NaN is survivable")
	T.truthy(B.take(nil), "and so is nothing at all")
end)

T.test("reset clears the counters as well as the ceiling", function()
	B.reset(1)
	B.take(1.0)
	B.take(1.0)
	T.gt(B.overruns(), 0, "an overrun was recorded")
	B.reset(8)
	T.eq(B.overruns(), 0, "a reset clears it")
	T.eq(B.spent(), 0, "and the frame count")
end)
