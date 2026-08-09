-- analysis/threat_score.lua -- pure danger scoring. No engine, no side effects.
--
-- The doctrine being encoded: rank by how fast something can hurt the crew, not
-- by how close it is. Vanilla ranks by distance and that is why bots shoot the
-- nearest cop while a Bulldozer walks into the room.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	return mock.load("analysis/threat_score.lua"), ns
end

local function threat(o)
	o = o or {}
	return {
		key = o.key or "t1",
		pos = o.pos or { x = o.dis or 500, y = 0, z = 0 },
		dis = o.dis or 500,
		verified = o.verified ~= false,
		reaction = o.reaction or 12,
		is_special = o.is_special or false,
		is_shield = o.is_shield or false,
		alert_t = o.alert_t,
		dmg_t = o.dmg_t,
		mark_t = o.mark_t,
		seen_by = o.seen_by or 1,
	}
end

local function ctx(o)
	o = o or {}
	return {
		t = o.t or 100,
		players = o.players or {},
		bots = o.bots or {},
		protect_radius = o.protect_radius or 900,
	}
end

T.test("a closer threat scores higher than an identical distant one", function()
	local S = fresh()
	T.truthy(S.score(threat({ dis = 300 }), ctx()) > S.score(threat({ dis = 2000 }), ctx()))
end)

T.test("a special outranks an ordinary cop that is closer", function()
	local S = fresh()
	local dozer = S.score(threat({ dis = 1500, is_special = true }), ctx())
	local cop = S.score(threat({ dis = 400 }), ctx())
	T.truthy(dozer > cop, "this is the single biggest failure of vanilla bot targeting")
end)

T.test("something that has just shot at us outranks something that has not", function()
	local S = fresh()
	local shooting = S.score(threat({ dis = 800, dmg_t = 99.5 }), ctx({ t = 100 }))
	local idle = S.score(threat({ dis = 800 }), ctx({ t = 100 }))
	T.truthy(shooting > idle)
end)

T.test("damage recency decays, so an old hit stops dominating", function()
	local S = fresh()
	local recent = S.score(threat({ dis = 800, dmg_t = 99 }), ctx({ t = 100 }))
	local stale = S.score(threat({ dis = 800, dmg_t = 40 }), ctx({ t = 100 }))
	T.truthy(recent > stale)
	T.near(stale, S.score(threat({ dis = 800 }), ctx({ t = 100 })), 1e-6,
		"past the decay window it contributes nothing at all")
end)

T.test("an unverified contact scores below a visible one", function()
	local S = fresh()
	T.truthy(S.score(threat({ dis = 500, verified = true }), ctx())
		> S.score(threat({ dis = 500, verified = false }), ctx()))
end)

T.test("a shield scores below an equivalent unshielded enemy", function()
	local S = fresh()
	T.truthy(S.score(threat({ dis = 500 }), ctx())
		> S.score(threat({ dis = 500, is_shield = true }), ctx()),
		"shooting a shield face-on is wasted ammunition")
end)

T.test("a marked enemy is promoted", function()
	local S = fresh()
	T.truthy(S.score(threat({ dis = 900, mark_t = 99 }), ctx({ t = 100 }))
		> S.score(threat({ dis = 900 }), ctx({ t = 100 })),
		"a called-out target is one the crew has agreed matters")
end)

T.test("a threat close to a human player is promoted", function()
	local S = fresh()
	local player = { key = "p1", pos = { x = 1000, y = 0, z = 0 }, health = 1 }
	local near_player = threat({ dis = 1000, pos = { x = 1100, y = 0, z = 0 } })
	local far_from_player = threat({ dis = 1000, pos = { x = 100, y = 900, z = 0 } })
	local c = ctx({ players = { player } })
	T.truthy(S.score(near_player, c) > S.score(far_from_player, c),
		"protecting the humans is the point of a teammate")
end)

T.test("a threat close to a downed teammate is promoted", function()
	local S = fresh()
	local downed = { key = "b2", pos = { x = 1000, y = 0, z = 0 }, health = 0, downed = true }
	local c = ctx({ bots = { downed } })
	T.truthy(S.score(threat({ dis = 1000, pos = { x = 1050, y = 0, z = 0 } }), c)
		> S.score(threat({ dis = 1000, pos = { x = 0, y = 1000, z = 0 } }), c),
		"you cannot revive someone while the cop standing over them is still shooting")
end)

T.test("scoring is a pure function of its inputs", function()
	local S = fresh()
	local th, c = threat({ dis = 700, dmg_t = 95 }), ctx()
	local first = S.score(th, c)
	for _ = 1, 20 do T.eq(S.score(th, c), first) end
end)

T.test("scoring does not mutate the threat it is given", function()
	local S = fresh()
	local th = threat({ dis = 700 })
	local before = {}
	for k, v in pairs(th) do before[k] = v end
	S.score(th, ctx())
	for k, v in pairs(before) do
		if type(v) ~= "table" then T.eq(th[k], v, "field " .. k .. " was modified") end
	end
end)

T.test("a score is always a finite number", function()
	local S = fresh()
	for _, th in ipairs({
		threat({ dis = 0 }),
		threat({ dis = math.huge }),
		threat({ dis = -50 }),
		threat({ dis = 500, alert_t = math.huge }),
	}) do
		local v = S.score(th, ctx())
		T.eq(type(v), "number")
		T.truthy(v == v, "NaN would poison every comparison downstream")
		T.truthy(v < math.huge and v > -math.huge)
	end
end)

T.test("a missing context is tolerated", function()
	local S = fresh()
	T.eq(type(S.score(threat(), nil)), "number")
end)

T.test("rank returns the threats ordered most dangerous first", function()
	local S = fresh()
	local list = {
		threat({ key = "far_cop", dis = 2000 }),
		threat({ key = "dozer", dis = 1800, is_special = true }),
		threat({ key = "near_cop", dis = 300 }),
	}
	local ranked = S.rank(list, ctx())
	T.eq(ranked[1].key, "dozer")
	T.eq(ranked[#ranked].key, "far_cop")
end)

T.test("rank breaks ties by key, so equal threats never shuffle", function()
	local S = fresh()
	local a = threat({ key = "aaa", dis = 500 })
	local b = threat({ key = "bbb", dis = 500 })
	T.eq(S.rank({ a, b }, ctx())[1].key, "aaa")
	T.eq(S.rank({ b, a }, ctx())[1].key, "aaa")
end)

T.test("rank writes the score onto a copy, not the input", function()
	local S = fresh()
	local th = threat({ key = "t1" })
	local ranked = S.rank({ th }, ctx())
	T.truthy(ranked[1].score, "the ranked record carries its score")
	T.eq(th.score, nil, "the caller's threat record is left alone")
end)
