-- world/threats.lua -- what the crew can see, and nothing else.
--
-- The central invariant: the mod may only reason about enemies the bots have
-- already detected through the engine's own perception. Reading a global enemy
-- list would be a wallhack, however good the tactics built on it were.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine({ groupai = { whisper_mode = false, enemy_weapons_hot = true } })
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("core/profiles.lua")
	mock.load("world/geometry.lua")
	return mock.load("world/threats.lua"), ns
end

-- A bot record as world/roster produces, carrying what that bot has detected.
local function bot(name, detected, x)
	local unit = mock.unit({ name = name, detected = detected, position = _G.Vector3(x or 0, 0, 0) })
	return { key = unit:key(), unit = unit, pos = { x = x or 0, y = 0, z = 0 }, health = 1 }
end

local function seen(list)
	local out = {}
	for _, a in ipairs(list) do out[a.u_key] = a end
	return out
end

T.test("an enemy a bot has detected becomes a threat", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1", dis = 600 })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ cop })) } }, 0)
	T.eq(#snap.threats, 1)
	T.eq(snap.threats[1].key, cop.u_key)
end)

T.test("an enemy nobody has detected never appears", function()
	local Th = fresh()
	-- The wallhack test. The cop exists in the world; no bot has seen it.
	local snap = Th.snapshot({ bots = { bot("bot1", {}) } }, 0)
	T.eq(#snap.threats, 0, "the mod must not know about enemies the bots cannot see")
end)

T.test("an unidentified contact is not yet a threat", function()
	local Th = fresh()
	local ghost = mock.attention({ name = "cop1", identified = false })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ ghost })) } }, 0)
	T.eq(#snap.threats, 0, "the engine has not confirmed what it is yet")
end)

T.test("a non-hostile contact is not a threat", function()
	local Th = fresh()
	local civ = mock.attention({ name = "civ1", reaction = _G.AIAttentionObject.REACT_IDLE })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ civ })) } }, 0)
	T.eq(#snap.threats, 0, "a civilian is not something to shoot at")
end)

T.test("an enemy seen by two bots appears once", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1", dis = 600 })
	local snap = Th.snapshot({
		bots = { bot("bot1", seen({ cop })), bot("bot2", seen({ cop }), 300) },
	}, 0)
	T.eq(#snap.threats, 1, "the crew shares one picture, not one per bot")
	T.eq(snap.threats[1].seen_by, 2, "but we remember how many saw it")
end)

T.test("an enemy beyond the horizon is dropped", function()
	local Th, ns = fresh()
	ns.config:set("threat_horizon", 1000)
	local far = mock.attention({ name = "cop1", position = _G.Vector3(5000, 0, 0) })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ far })) } }, 0)
	T.eq(#snap.threats, 0, "a cop three rooms away is not part of this fight")
end)

T.test("distance is measured to the nearest bot, not the first one", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1", position = _G.Vector3(1000, 0, 0) })
	local snap = Th.snapshot({
		bots = { bot("bot1", seen({ cop }), 0), bot("bot2", seen({ cop }), 900) },
	}, 0)
	T.near(snap.threats[1].dis, 100, 1, "the bot standing next to it is what matters")
end)

T.test("the snapshot is capped, keeping the closest", function()
	local Th, ns = fresh()
	ns.config:set("max_threats", 4)
	local list = {}
	for i = 1, 20 do
		list[i] = mock.attention({ name = string.format("cop%02d", i), position = _G.Vector3(i * 50, 0, 0) })
	end
	local snap = Th.snapshot({ bots = { bot("bot1", seen(list)) } }, 0)
	T.eq(#snap.threats, 4, "a forty-cop wave must not grow the tick")
	for _, th in ipairs(snap.threats) do
		T.truthy(th.dis <= 200, "the ones kept are the near ones")
	end
end)

T.test("specials are never dropped by the cap", function()
	local Th, ns = fresh()
	ns.config:set("max_threats", 4)
	local list = {}
	for i = 1, 20 do
		list[i] = mock.attention({ name = string.format("cop%02d", i), position = _G.Vector3(i * 50, 0, 0) })
	end
	list[#list + 1] = mock.attention({
		name = "dozer", position = _G.Vector3(1400, 0, 0), tweak_table = "tank",
	})
	local snap = Th.snapshot({ bots = { bot("bot1", seen(list)) } }, 0)
	local found
	for _, th in ipairs(snap.threats) do if th.is_special then found = true end end
	T.truthy(found, "budget pressure must never be the reason a Bulldozer is ignored")
end)

T.test("threats come back in a stable order", function()
	local Th = fresh()
	local list = {}
	for i = 1, 8 do
		list[i] = mock.attention({ name = string.format("cop%02d", i), position = _G.Vector3(500, 0, 0) })
	end
	local b = bot("bot1", seen(list))
	local function order()
		local names = {}
		for i, th in ipairs(Th.snapshot({ bots = { b } }, 0).threats) do names[i] = tostring(th.key) end
		return table.concat(names, ",")
	end
	T.eq(order(), order(), "equidistant threats must not shuffle between ticks")
end)

T.test("positions are converted to plain records once", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1" })
	local th = Th.snapshot({ bots = { bot("bot1", seen({ cop })) } }, 0).threats[1]
	T.falsy(mock.is_vec3(th.pos))
	T.truthy(th.pos.x ~= nil)
end)

T.test("a dead enemy unit is skipped", function()
	local Th = fresh()
	local dead = mock.attention({ name = "cop1", unit = mock.unit({ name = "cop1", alive = false }) })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ dead })) } }, 0)
	T.eq(#snap.threats, 0)
end)

T.test("a bot with no logic data yet is skipped without raising", function()
	local Th = fresh()
	local unit = mock.unit({ name = "bot1" })
	unit.brain = function() return {} end
	local snap = Th.snapshot({ bots = { { key = unit:key(), unit = unit, pos = { x = 0, y = 0, z = 0 } } } }, 0)
	T.eq(#snap.threats, 0, "a bot that has just spawned has not perceived anything yet")
end)

T.test("shields and specials are flagged for the scoring layer", function()
	local Th = fresh()
	local shield = mock.attention({ name = "shield1", tweak_table = "shield" })
	local dozer = mock.attention({ name = "dozer1", tweak_table = "tank" })
	local snap = Th.snapshot({ bots = { bot("bot1", seen({ shield, dozer })) } }, 0)
	local flags = {}
	for _, th in ipairs(snap.threats) do
		flags[th.is_shield and "shield" or (th.is_special and "special" or "plain")] = true
	end
	T.truthy(flags.shield)
	T.truthy(flags.special)
end)

T.test("each threat records which bots can actually see it", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1" })
	local b1, b2 = bot("bot1", seen({ cop })), bot("bot2", {}, 300)
	local th = Th.snapshot({ bots = { b1, b2 } }, 0).threats[1]
	T.truthy(th.seen_by_keys[b1.key], "the bot that saw it is recorded")
	T.falsy(th.seen_by_keys[b2.key], "the bot that did not must not be told to shoot it")
end)

T.test("an empty crew produces an empty threat picture", function()
	local Th = fresh()
	local snap = Th.snapshot({ bots = {} }, 0)
	T.eq(#snap.threats, 0)
end)

T.test("a Bulldozer is a special", function()
	-- The regression that shipped: is_special was read from
	-- attention.is_very_dangerous, which coplogicbase.lua:795 sets for taser and
	-- spooc ONLY. Every Bulldozer was scored as an ordinary cop.
	local Th = fresh()
	local dozer = mock.attention({ name = "dozer", tweak_table = "tank" })
	T.falsy(dozer.is_very_dangerous, "the engine does not flag a tank as very dangerous")
	local th = Th.snapshot({ bots = { bot("bot1", seen({ dozer })) } }, 0).threats[1]
	T.truthy(th.is_special, "and yet it is unmistakably a special")
end)

T.test("every character the engine gives a priority_shout is a special", function()
	local Th = fresh()
	for _, tweak in ipairs({ "tank", "taser", "spooc", "sniper", "medic" }) do
		local att = mock.attention({ name = tweak, tweak_table = tweak })
		local th = Th.snapshot({ bots = { bot("b_" .. tweak, seen({ att })) } }, 0).threats[1]
		T.truthy(th.is_special, tweak .. " should be a special")
	end
end)

T.test("an ordinary cop is not a special", function()
	local Th = fresh()
	local cop = mock.attention({ name = "cop1", tweak_table = "cop" })
	T.falsy(Th.snapshot({ bots = { bot("bot1", seen({ cop })) } }, 0).threats[1].is_special)
end)

T.test("a shield is not treated as a special despite its priority_shout", function()
	local Th = fresh()
	local shield = mock.attention({ name = "shield1", tweak_table = "shield" })
	local th = Th.snapshot({ bots = { bot("bot1", seen({ shield })) } }, 0).threats[1]
	T.truthy(th.is_shield)
	T.falsy(th.is_special, "shooting a shield face-on is wasted ammunition")
end)

T.test("taser and cloaker carry the extra very-dangerous flag", function()
	local Th = fresh()
	for _, tweak in ipairs({ "taser", "spooc" }) do
		local att = mock.attention({ name = tweak, tweak_table = tweak })
		local th = Th.snapshot({ bots = { bot("b_" .. tweak, seen({ att })) } }, 0).threats[1]
		T.truthy(th.is_very_dangerous, tweak .. " loses its second-tier flag")
	end
	local dozer = mock.attention({ name = "dozer", tweak_table = "tank" })
	T.falsy(Th.snapshot({ bots = { bot("bd", seen({ dozer })) } }, 0).threats[1].is_very_dangerous)
end)
