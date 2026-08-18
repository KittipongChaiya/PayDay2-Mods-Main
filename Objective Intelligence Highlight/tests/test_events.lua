-- Objective Intelligence Highlight :: event bus

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("core/events.lua")
	OIH.log:set_level(OIH.log.TRACE)
	mock.clear_log()
	return OIH
end

T.test("queued events are delivered on drain, not on queue", function()
	local OIH = fresh()
	local seen = {}
	OIH.events:on("thing", "t", function(data) seen[#seen + 1] = data.n end)

	OIH.events:queue("thing", { n = 1 })
	T.eq(#seen, 0, "queueing does not dispatch")
	T.eq(OIH.events:pending(), 1, "event is pending")

	T.eq(OIH.events:drain(), 1, "one event drained")
	T.eq(#seen, 1, "handler ran on drain")
	T.eq(seen[1], 1, "payload delivered")
end)

T.test("drain of an empty queue is a no-op", function()
	local OIH = fresh()
	T.eq(OIH.events:drain(), 0, "nothing to do")
end)

T.test("events with no subscriber are discarded quietly", function()
	local OIH = fresh()
	OIH.events:queue("unheard", {})
	T.eq(OIH.events:drain(), 1, "event still counted as handled")
end)

T.test("multiple subscribers all receive the event", function()
	local OIH = fresh()
	local a, b = 0, 0
	OIH.events:on("e", "a", function() a = a + 1 end)
	OIH.events:on("e", "b", function() b = b + 1 end)
	OIH.events:queue("e", {})
	OIH.events:drain()
	T.eq(a, 1, "first subscriber ran")
	T.eq(b, 1, "second subscriber ran")
end)

T.test("re-registering an id replaces rather than duplicates", function()
	local OIH = fresh()
	local n = 0
	OIH.events:on("e", "same", function() n = n + 1 end)
	OIH.events:on("e", "same", function() n = n + 10 end)
	OIH.events:queue("e", {})
	OIH.events:drain()
	T.eq(n, 10, "only the latest registration ran")
end)

T.test("off removes a subscriber", function()
	local OIH = fresh()
	local n = 0
	OIH.events:on("e", "x", function() n = n + 1 end)
	OIH.events:off("e", "x")
	OIH.events:queue("e", {})
	OIH.events:drain()
	T.eq(n, 0, "unsubscribed handler did not run")
end)

T.test("a failing handler does not stop the others or the drain", function()
	local OIH = fresh()
	local reached = false
	OIH.events:on("e", "bad", function() error("handler exploded") end)
	OIH.events:on("e", "good", function() reached = true end)
	OIH.events:queue("e", {})
	T.eq(OIH.events:drain(), 1, "drain completed")
	T.truthy(reached, "the surviving handler still ran")
end)

T.test("events queued during a drain are deferred to the next drain", function()
	local OIH = fresh()
	local order = {}
	OIH.events:on("first", "t", function()
		order[#order + 1] = "first"
		OIH.events:queue("second", {})
	end)
	OIH.events:on("second", "t", function() order[#order + 1] = "second" end)

	OIH.events:queue("first", {})
	T.eq(OIH.events:drain(), 1, "only the original batch dispatched")
	T.eq(#order, 1, "re-entrant event deferred")
	T.eq(OIH.events:drain(), 1, "deferred event dispatched next time")
	T.eq(order[2], "second", "ordering preserved")
end)

T.test("the queue is bounded and counts what it drops", function()
	local OIH = fresh()
	for _ = 1, OIH.events.QUEUE_LIMIT do
		T.truthy(OIH.events:queue("e", {}), "accepted below the limit")
	end
	T.falsy(OIH.events:queue("e", {}), "rejected at the limit")
	T.eq(OIH.events:dropped(), 1, "drop counted")
	T.eq(OIH.events:pending(), OIH.events.QUEUE_LIMIT, "queue capped")
end)

T.test("clear discards pending work and resets the drop count", function()
	local OIH = fresh()
	OIH.events:queue("e", {})
	OIH.events:clear()
	T.eq(OIH.events:pending(), 0, "queue emptied")
	T.eq(OIH.events:dropped(), 0, "drop count reset")
end)
