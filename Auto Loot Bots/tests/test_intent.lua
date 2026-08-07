-- Auto Loot Bots :: unit tests for intent prediction (v5 situational awareness)
--
-- The mod takes no player commands by design, so cooperating with the crew means
-- INFERRING what each player is trying to do from what they are observably doing.
-- This is explicitly heuristic -- the engine exposes no player intent -- so every
-- prediction carries a confidence, and the tests below pin both the ordering of
-- the rules and the honesty of that confidence.
--
-- Position tracking here is also the module most exposed to the Vector3 userdata
-- contract: speeds come from comparing this scan's position with the last one, so
-- a stored bare {x,y,z} table would access-violate on the next scan in-engine.
-- `stores positions as real Vector3 copies` is the regression test for that.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	-- v5.7: intent reads the SUSTAINED danger question through the authority
	-- instead of carrying its own influence-then-threat fallback chain.
	mock.load("intel/danger.lua")
	mock.load("intel/intent.lua")
	return _G.AutoLootBots
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end

--== pure: speed =============================================================

T.test("compute_speed is zero on a first sighting", function()
	local ALB = load()
	T.eq(ALB.intent.compute_speed(nil, P(100, 0), 0.5), 0)
end)

T.test("compute_speed divides distance by elapsed time", function()
	local ALB = load()
	T.near(ALB.intent.compute_speed(P(0, 0), P(200, 0), 0.5), 400, 1e-9)
end)

T.test("compute_speed rejects a zero or absurd dt", function()
	local ALB = load()
	T.eq(ALB.intent.compute_speed(P(0, 0), P(200, 0), 0), 0)
	T.eq(ALB.intent.compute_speed(P(0, 0), P(9000, 0), 60), 0,
		"a pause or level load is not sprinting")
end)

--== pure: who is reviving whom ==============================================

local function actor(key, x) return { key = key, pos = P(x, 0) } end

T.test("the nearest actor within range is presumed the reviver", function()
	local ALB = load()
	local out = ALB.intent.assign_revives(
		{ actor("far", 2000), actor("near", 100) },
		{ { pos = P(0, 0) } }, 2500)
	T.eq(out.near, 1, "the closest crew member is who you'd expect to go")
	T.falsy(out.far)
end)

T.test("nobody is presumed the reviver from outside the range", function()
	local ALB = load()
	local out = ALB.intent.assign_revives({ actor("a", 9000) }, { { pos = P(0, 0) } }, 2500)
	T.eq(next(out), nil)
end)

T.test("one actor is not presumed to be reviving two people at once", function()
	local ALB = load()
	local out = ALB.intent.assign_revives(
		{ actor("only", 0) },
		{ { pos = P(100, 0) }, { pos = P(200, 0) } }, 2500)
	local n = 0
	for _ in pairs(out) do n = n + 1 end
	T.eq(n, 1)
	T.eq(out.only, 1, "assigned to the nearer of the two")
end)

T.test("two downed with two actors pairs them off", function()
	local ALB = load()
	local out = ALB.intent.assign_revives(
		{ actor("a", 0), actor("b", 5000) },
		{ { pos = P(100, 0) }, { pos = P(5100, 0) } }, 2500)
	T.eq(out.a, 1)
	T.eq(out.b, 2)
end)

T.test("no downed allies means nobody is reviving", function()
	local ALB = load()
	T.eq(next(ALB.intent.assign_revives({ actor("a", 0) }, {}, 2500)), nil)
end)

--== pure: the prediction rules ==============================================

local OPTS = { combat_danger = 1.5, advance_speed = 150, confident = 0.9, inferred = 0.6 }

T.test("carrying a bag reads as securing loot, with high confidence", function()
	local ALB = load()
	local p = ALB.intent.predict({ carrying = true, danger = 5, speed = 900 }, OPTS)
	T.eq(p.intent, "secure_loot")
	T.eq(p.confidence, 0.9, "carrying is observed, not guessed")
end)

T.test("a presumed reviver reads as reviving even under fire", function()
	local ALB = load()
	local p = ALB.intent.predict({ reviving = true, danger = 5 }, OPTS)
	T.eq(p.intent, "revive")
end)

T.test("standing in danger reads as fighting", function()
	local ALB = load()
	local p = ALB.intent.predict({ danger = 3 }, OPTS)
	T.eq(p.intent, "combat")
	T.eq(p.confidence, 0.6, "inferred from position, so not certain")
end)

T.test("moving quickly through safe ground reads as advancing", function()
	local ALB = load()
	T.eq(ALB.intent.predict({ danger = 0, speed = 400 }, OPTS).intent, "advance")
end)

T.test("still and safe reads as idle", function()
	local ALB = load()
	local p = ALB.intent.predict({ danger = 0, speed = 10 }, OPTS)
	T.eq(p.intent, "idle")
end)

T.test("carrying outranks every other reading", function()
	local ALB = load()
	T.eq(ALB.intent.predict(
		{ carrying = true, reviving = true, danger = 9, speed = 900 }, OPTS).intent,
		"secure_loot")
end)

T.test("an empty state is idle rather than an error", function()
	local ALB = load()
	T.eq(ALB.intent.predict({}, OPTS).intent, "idle")
end)

--== manager =================================================================

local function player(key, x, opts)
	opts = opts or {}
	local u = { _alive = true }
	u.key = function() return key end
	u.position = function() return P(x, 0) end
	u.movement = function() return { downed = function() return opts.downed == true end } end
	u.character_damage = function() return { need_revive = function() return opts.downed == true end } end
	return u
end

-- Stand the world model up with a given roster, so the intent manager reads the
-- same snapshot every other v5 layer does.
local function snapshot(ALB, players, downed)
	ALB.world_model = {
		snapshot = function()
			return {
				in_heist = true, t = 0,
				team = { players = players or {}, downed = downed or {}, allies = players or {} },
			}
		end,
	}
end

T.test("tick predicts an intent for every player and publishes it", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 0) })
	ALB.intent:tick(0)
	local fact = ALB.blackboard:get("predicted_intent")
	T.truthy(fact)
	T.truthy(fact.p1, "keyed by the player's unit key")
	T.eq(fact.p1.intent, "idle")
end)

T.test("a carrying player is read as securing loot", function()
	local ALB = load()
	local p = player("p1", 0)
	snapshot(ALB, { p })
	ALB.bots.is_carrying = function() return true end
	ALB.intent:tick(0)
	T.eq(ALB.intent:of("p1").intent, "secure_loot")
end)

T.test("a player near a downed ally is read as reviving", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 100) }, { player("d1", 0, { downed = true }) })
	ALB.intent:tick(0)
	T.eq(ALB.intent:of("p1").intent, "revive")
end)

T.test("a player standing in danger is read as fighting", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 0) })
	ALB.influence = { danger_at = function() return 5 end }
	ALB.intent:tick(0)
	T.eq(ALB.intent:of("p1").intent, "combat")
end)

T.test("a player who moved a long way between scans is read as advancing", function()
	local ALB = load()
	local x = 0
	local p = { _alive = true, key = function() return "p1" end,
		position = function() return P(x, 0) end }
	snapshot(ALB, { p })
	ALB.intent:tick(0)
	x = 500
	ALB.intent:tick(0.5)      -- 1000 units/s
	T.eq(ALB.intent:of("p1").intent, "advance")
end)

T.test("stores positions as real Vector3 copies, not bare tables", function()
	-- The stored position is fed straight back into mvector3.distance next scan.
	-- A plain {x,y,z} table access-violates there in-engine (a shipped crash, once).
	local ALB = load()
	snapshot(ALB, { player("p1", 0) })
	ALB.intent:tick(0)
	local tracked = ALB.intent._last_pos.p1
	T.truthy(mock.is_vec3(tracked), "tracked position must be a Vector3")
	T.eq(tracked.x, 0)
end)

T.test("a departed player is forgotten rather than tracked forever", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 0), player("p2", 0) })
	ALB.intent:tick(0)
	snapshot(ALB, { player("p1", 0) })
	ALB.intent:tick(1)
	T.truthy(ALB.intent:of("p1"))
	T.falsy(ALB.intent:of("p2"))
	T.falsy(ALB.intent._last_pos.p2)
end)

T.test("of() returns nil for an unknown player rather than erroring", function()
	local ALB = load()
	snapshot(ALB, {})
	ALB.intent:tick(0)
	T.eq(ALB.intent:of("nobody"), nil)
end)

T.test("a disabled intent layer predicts nothing and clears its fact", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 0) })
	ALB.intent:tick(0)
	T.truthy(ALB.blackboard:get("predicted_intent"))
	ALB.settings.intent_prediction = false
	ALB.intent:tick(1)
	T.falsy(ALB.blackboard:get("predicted_intent"))
	T.eq(ALB.intent:of("p1"), nil)
end)

T.test("tick does nothing outside a heist", function()
	local ALB = load()
	ALB.world_model = { snapshot = function() return { in_heist = false, team = {} } end }
	ALB.intent:tick(0)
	T.falsy(ALB.blackboard:get("predicted_intent"))
end)

T.test("tick fails safe when a player accessor throws", function()
	local ALB = load()
	local bad = { _alive = true, key = function() error("boom") end,
		position = function() error("boom") end }
	snapshot(ALB, { bad, player("p1", 0) })
	local ok = pcall(function() ALB.intent:tick(0) end)
	T.truthy(ok, "one broken unit must not abort the whole prediction")
	T.truthy(ALB.intent:of("p1"), "the healthy player is still predicted")
end)

T.test("on_stop clears predictions so nothing leaks between heists", function()
	local ALB = load()
	snapshot(ALB, { player("p1", 0) })
	ALB.intent:tick(0)
	ALB.intent:on_stop()
	T.eq(ALB.intent:of("p1"), nil)
	T.falsy(ALB.blackboard:get("predicted_intent"))
end)

T.test("intent registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "intent" then found = true end
	end
	T.truthy(found)
end)
