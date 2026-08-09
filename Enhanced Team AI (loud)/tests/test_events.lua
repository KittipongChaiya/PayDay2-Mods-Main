-- core/events.lua -- the tiny pub/sub the gate uses to announce transitions.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	return mock.load("core/events.lua")
end

T.test("a subscriber receives a published event", function()
	local E = fresh()
	local seen
	E:subscribe("loud_opened", "test", function(v) seen = v end)
	E:publish("loud_opened", 42)
	T.eq(seen, 42)
end)

T.test("unsubscribing stops delivery", function()
	local E = fresh()
	local hits = 0
	E:subscribe("loud_opened", "test", function() hits = hits + 1 end)
	E:publish("loud_opened")
	E:unsubscribe("loud_opened", "test")
	E:publish("loud_opened")
	T.eq(hits, 1)
end)

T.test("re-subscribing the same key replaces rather than duplicates", function()
	local E = fresh()
	local hits = 0
	E:subscribe("loud_opened", "test", function() hits = hits + 1 end)
	E:subscribe("loud_opened", "test", function() hits = hits + 1 end)
	E:publish("loud_opened")
	T.eq(hits, 1, "a module that reloads must not end up subscribed twice")
end)

T.test("subscribers run in a deterministic order", function()
	local E = fresh()
	local order = {}
	-- Registered out of alphabetical order on purpose.
	E:subscribe("tick", "zulu", function() order[#order + 1] = "zulu" end)
	E:subscribe("tick", "alpha", function() order[#order + 1] = "alpha" end)
	E:subscribe("tick", "mike", function() order[#order + 1] = "mike" end)
	E:publish("tick")
	T.eq(table.concat(order, ","), "alpha,mike,zulu", "delivery order is by key, not by hash order")
end)

T.test("one failing subscriber does not stop the others", function()
	local E = fresh()
	local reached
	E:subscribe("tick", "aaa_broken", function() error("boom") end)
	E:subscribe("tick", "bbb_fine", function() reached = true end)
	E:publish("tick")
	T.truthy(reached, "a crash in one listener must not silence the rest of the mod")
end)

T.test("publishing an event with no subscribers is harmless", function()
	local E = fresh()
	E:publish("nobody_listening", 1, 2, 3)
end)

T.test("clear removes every subscription", function()
	local E = fresh()
	local hits = 0
	E:subscribe("tick", "test", function() hits = hits + 1 end)
	E:clear()
	E:publish("tick")
	T.eq(hits, 0)
end)
