-- Auto Loot Bots :: unit tests for the event bus (core/events.lua)

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")        -- events uses ALB.log:c for guarded debug logging
mock.load("core/events.lua")

local E = _G.AutoLootBots.events

T.test("emit with no subscribers returns 0", function()
	T.eq(E:emit("nobody_home", {}), 0)
end)

T.test("subscribe then emit delivers the payload", function()
	local got
	E:subscribe("hello", "k1", function(d) got = d.v end)
	local n = E:emit("hello", { v = 42 })
	T.eq(n, 1)
	T.eq(got, 42)
end)

T.test("re-subscribing the same key replaces (no duplicate)", function()
	local calls = 0
	E:subscribe("dup", "k", function() calls = calls + 1 end)
	E:subscribe("dup", "k", function() calls = calls + 10 end)
	E:emit("dup", {})
	T.eq(calls, 10)
end)

T.test("unsubscribe stops delivery and reindexes the rest", function()
	local a, b = 0, 0
	E:subscribe("multi", "a", function() a = a + 1 end)
	E:subscribe("multi", "b", function() b = b + 1 end)
	T.truthy(E:unsubscribe("multi", "a"))
	E:emit("multi", {})
	T.eq(a, 0)
	T.eq(b, 1)
end)

T.test("queue defers until pump", function()
	local hits = 0
	E:subscribe("q", "k", function() hits = hits + 1 end)
	E:queue("q", {})
	E:queue("q", {})
	T.eq(hits, 0)
	T.eq(E:queued_count(), 2)
	T.eq(E:pump(), 2)
	T.eq(hits, 2)
	T.eq(E:queued_count(), 0)
end)

T.test("a throwing handler does not break the others", function()
	local good_ran = false
	E:subscribe("mix", "bad", function() error("boom") end)
	E:subscribe("mix", "good", function() good_ran = true end)
	local n = E:emit("mix", {})
	T.truthy(good_ran)
	T.eq(n, 1) -- only the good handler counts as run
end)

T.test("events queued during a pump are deferred to the next pump", function()
	E:clear_all()
	local seq = {}
	E:subscribe("chain", "k", function(d)
		seq[#seq + 1] = d.n
		if d.n == 1 then E:queue("chain", { n = 2 }) end
	end)
	E:queue("chain", { n = 1 })
	E:pump()
	T.eq(#seq, 1)      -- only n=1 delivered this pump
	E:pump()
	T.eq(#seq, 2)
	T.eq(seq[2], 2)
end)

T.test("invalid subscribe/queue calls are rejected, not fatal", function()
	T.falsy(E:subscribe("", "k", function() end))
	T.falsy(E:subscribe("x", nil, function() end))
	T.falsy(E:subscribe("x", "k", "not a function"))
	T.falsy(E:queue("", {}))
end)
