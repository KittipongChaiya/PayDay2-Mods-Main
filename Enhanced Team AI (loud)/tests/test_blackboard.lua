-- core/blackboard.lua -- the only channel between the thinking layer and the
-- engine wrappers. The wrappers read; nothing else does.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	return mock.load("core/blackboard.lua")
end

T.test("advice written for a bot can be read back", function()
	local BB = fresh()
	local key = mock.opaque_key("bot1")
	BB:set_advice(key, { role = "anchor" }, 0, 5)
	local advice = BB:advice(key, 1)
	T.truthy(advice)
	T.eq(advice.role, "anchor")
end)

T.test("advice for an unknown bot is nil, not an empty table", function()
	local BB = fresh()
	T.eq(BB:advice(mock.opaque_key("nobody"), 0), nil,
		"a caller must be able to tell 'no advice' from 'advice with nothing in it'")
end)

T.test("advice expires, so a stale plan is never acted on", function()
	local BB = fresh()
	local key = mock.opaque_key("bot1")
	BB:set_advice(key, { role = "anchor" }, 0, 2)
	T.truthy(BB:advice(key, 1.9), "still fresh")
	T.eq(BB:advice(key, 2.1), nil, "past its expiry it is gone")
end)

T.test("writing advice again replaces the previous record", function()
	local BB = fresh()
	local key = mock.opaque_key("bot1")
	BB:set_advice(key, { role = "anchor" }, 0, 5)
	BB:set_advice(key, { role = "flanker" }, 1, 5)
	T.eq(BB:advice(key, 2).role, "flanker")
end)

T.test("advice is stored per bot and does not bleed between them", function()
	local BB = fresh()
	local a, b = mock.opaque_key("bot1"), mock.opaque_key("bot2")
	BB:set_advice(a, { role = "anchor" }, 0, 5)
	BB:set_advice(b, { role = "flanker" }, 0, 5)
	T.eq(BB:advice(a, 1).role, "anchor")
	T.eq(BB:advice(b, 1).role, "flanker")
end)

T.test("prune drops advice for bots that are no longer in the roster", function()
	local BB = fresh()
	local a, b = mock.opaque_key("bot1"), mock.opaque_key("bot2")
	BB:set_advice(a, { role = "anchor" }, 0, 60)
	BB:set_advice(b, { role = "flanker" }, 0, 60)
	BB:prune({ [a] = true })
	T.truthy(BB:advice(a, 1), "the surviving bot keeps its advice")
	T.eq(BB:advice(b, 1), nil, "a dead bot's record is released")
end)

T.test("prune with an empty roster clears everything", function()
	local BB = fresh()
	BB:set_advice(mock.opaque_key("bot1"), { role = "anchor" }, 0, 60)
	BB:prune({})
	T.eq(BB:count(), 0, "records must not accumulate across a whole heist")
end)

T.test("keys are returned in a deterministic order", function()
	local BB = fresh()
	local keys = {}
	for i = 1, 6 do keys[i] = mock.opaque_key(string.format("bot%d", i)) end
	for _, i in ipairs({ 4, 1, 6, 2, 5, 3 }) do
		BB:set_advice(keys[i], { role = "anchor" }, 0, 60)
	end
	local first = table.concat((function()
		local t = {}
		for i, k in ipairs(BB:keys()) do t[i] = tostring(k) end
		return t
	end)(), ",")
	T.eq(first, "key:bot1,key:bot2,key:bot3,key:bot4,key:bot5,key:bot6")
end)

T.test("clear empties the board", function()
	local BB = fresh()
	BB:set_advice(mock.opaque_key("bot1"), { role = "anchor" }, 0, 60)
	BB:clear()
	T.eq(BB:count(), 0)
end)

T.test("the crew-wide record is separate from per-bot advice", function()
	local BB = fresh()
	BB:set_crew({ focus_key = "k1" }, 0, 5)
	T.eq(BB:crew(1).focus_key, "k1")
	T.eq(BB:count(), 0, "crew state is not a bot")
end)

T.test("crew state expires too", function()
	local BB = fresh()
	BB:set_crew({ focus_key = "k1" }, 0, 2)
	T.eq(BB:crew(2.1), nil)
end)

T.test("a nil bot key is refused rather than stored under nil", function()
	local BB = fresh()
	T.falsy(BB:set_advice(nil, { role = "anchor" }, 0, 5))
	T.eq(BB:count(), 0)
end)
