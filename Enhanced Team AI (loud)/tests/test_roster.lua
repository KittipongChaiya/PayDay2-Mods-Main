-- world/roster.lua -- who is on the crew, read once per tick.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(criminals)
	mock.install_engine({ groupai = { whisper_mode = false, enemy_weapons_hot = true, criminals = criminals } })
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	return mock.load("world/roster.lua")
end

local function crew(list)
	local out = {}
	for _, c in ipairs(list) do out[c.unit:key()] = c end
	return out
end

T.test("AI teammates are collected", function()
	local R = fresh(crew({ mock.criminal({ name = "bot1" }), mock.criminal({ name = "bot2" }) }))
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 2)
end)

T.test("human players are kept separate from the bots", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "player1", ai = false }),
	}))
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 1, "only the AI is a bot")
	T.eq(#snap.players, 1, "the human is tracked, because the crew protects them")
end)

T.test("sentry guns and other deployables are not crew", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "sentry", ai = false, is_deployable = true }),
	}))
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 1)
	T.eq(#snap.players, 0, "a sentry gun is not a teammate to protect")
end)

T.test("a dead unit is dropped", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "bot2", alive = false }),
	}))
	T.eq(#R.snapshot(0).bots, 1, "calling into a dead unit is how this mod would crash")
end)

T.test("a record with no unit at all is dropped", function()
	local criminals = crew({ mock.criminal({ name = "bot1" }) })
	criminals[mock.opaque_key("ghost")] = { ai = true, unit = nil }
	local R = fresh(criminals)
	T.eq(#R.snapshot(0).bots, 1)
end)

T.test("a downed bot is present but flagged", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "bot2", need_revive = true }),
	}))
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 2, "a downed bot is still crew -- somebody has to go and get it")
	local downed = 0
	for _, b in ipairs(snap.bots) do if b.downed then downed = downed + 1 end end
	T.eq(downed, 1)
end)

T.test("positions are plain records, not engine vectors", function()
	local R = fresh(crew({ mock.criminal({ name = "bot1" }) }))
	local bot = R.snapshot(0).bots[1]
	T.truthy(bot.pos and bot.pos.x, "a position was read")
	T.falsy(mock.is_vec3(bot.pos), "the Vector3 is converted once, here, and never again")
end)

T.test("bots come back in a stable order", function()
	local list = {}
	for i = 1, 6 do list[i] = mock.criminal({ name = string.format("bot%d", i) }) end
	local R = fresh(crew(list))

	local function order()
		local names = {}
		for i, b in ipairs(R.snapshot(0).bots) do names[i] = tostring(b.key) end
		return table.concat(names, ",")
	end
	T.eq(order(), order(), "two reads of an unchanged crew agree")
	T.eq(order(), "key:bot1,key:bot2,key:bot3,key:bot4,key:bot5,key:bot6")
end)

T.test("by_key maps the raw engine key to the record", function()
	local bot = mock.criminal({ name = "bot1" })
	local R = fresh(crew({ bot }))
	local snap = R.snapshot(0)
	T.eq(snap.by_key[bot.unit:key()].key, bot.unit:key())
end)

T.test("an empty crew yields an empty snapshot rather than nil", function()
	local R = fresh({})
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 0)
	T.eq(#snap.players, 0)
end)

T.test("no group AI state yields an empty snapshot", function()
	local R = fresh({})
	_G.managers.groupai = nil
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 0, "between heists there is nobody to read")
end)

T.test("a unit that raises when read is skipped, not fatal", function()
	local criminals = crew({ mock.criminal({ name = "bot1" }) })
	local broken = mock.criminal({ name = "broken" })
	broken.unit.movement = function() error("mid-teardown") end
	criminals[broken.unit:key()] = broken
	local R = fresh(criminals)
	T.eq(#R.snapshot(0).bots, 1, "one bad unit must not cost the whole tick")
end)

T.test("health ratio is carried through for survival decisions", function()
	local R = fresh(crew({ mock.criminal({ name = "bot1", health_ratio = 0.3 }) }))
	T.near(R.snapshot(0).bots[1].health, 0.3)
end)

T.test("a bot marked dead is not crew at all", function()
	-- GroupAIStateBase sets record.status = "dead" on neutralisation, and alive()
	-- still returns true for a while afterwards.
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "corpse", status = "dead" }),
	}))
	T.eq(#R.snapshot(0).bots, 1, "a corpse must not be planned around")
end)

T.test("a removed bot is not crew either", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "gone", status = "removed" }),
	}))
	T.eq(#R.snapshot(0).bots, 1)
end)

T.test("a disabled bot is a casualty, not a corpse", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "down", status = "disabled" }),
	}))
	local snap = R.snapshot(0)
	T.eq(#snap.bots, 2, "somebody has to go and get it")
	local downed = 0
	for _, b in ipairs(snap.bots) do if b.downed then downed = downed + 1 end end
	T.eq(downed, 1)
end)

T.test("an electrified bot counts as down", function()
	local R = fresh(crew({ mock.criminal({ name = "tased", status = "electrified" }) }))
	T.truthy(R.snapshot(0).bots[1].downed)
end)

T.test("a dead human player is not a casualty", function()
	local R = fresh(crew({
		mock.criminal({ name = "bot1" }),
		mock.criminal({ name = "deadplayer", ai = false, status = "dead" }),
	}))
	T.eq(#R.snapshot(0).players, 0, "a threat standing over a corpse is not protecting anyone")
end)
