-- Auto Loot Bots :: firing-position election (v5.8)
--
-- The pure half of combat positioning: given candidate points and three scalar
-- questions (how dangerous, who holds the ground, can I see the focus target),
-- pick where a bot should stand to fight. The engine half is a behaviour
-- descriptor on the existing manager and is exercised in-game, not here.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua"); mock.load("core/registry.lua")
	mock.load("config.lua")
	mock.load("nav/placement.lua")
	mock.load("managers/behavior.lua")
	mock.load("combat_ai/positioning.lua")
	return _G.AutoLootBots.combat_positioning
end

local function P(x, y, z) return _G.Vector3(x, y or 0, z or 0) end

T.test("ring() lays n points at the requested radius", function()
	local PO = load()
	local pts = PO.ring(P(100, 100), 800, 8)
	T.eq(#pts, 8)
	for _, p in ipairs(pts) do
		local dx, dy = p.x - 100, p.y - 100
		local r = math.sqrt(dx * dx + dy * dy)
		T.truthy(math.abs(r - 800) < 1, "each point must sit on the ring")
	end
end)

T.test("a sightline to the focus beats a blind spot", function()
	local PO = load()
	local a, b = P(0, 0), P(1000, 0)
	local best = PO.best_position({ a, b }, {
		danger = function() return 0 end,
		advantage = function() return 0 end,
		sees_focus = function(p) return p.x > 500 end,
	}, { danger_limit = 2.0 })
	T.eq(best, b, "the position that can shoot must win")
end)

T.test("a hot position is excluded outright, whatever its angles", function()
	local PO = load()
	local hot, cool = P(0, 0), P(1000, 0)
	local best = PO.best_position({ hot, cool }, {
		danger = function(p) return p.x == 0 and 5 or 0.5 end,
		advantage = function(p) return p.x == 0 and 99 or 0 end,
		sees_focus = function() return true end,
	}, { danger_limit = 2.0 })
	T.eq(best, cool, "no firing angle is worth standing in the open")
end)

T.test("no acceptable candidate means no move", function()
	local PO = load()
	local best = PO.best_position({ P(0, 0), P(1, 1) }, {
		danger = function() return 9 end,
		advantage = function() return 0 end,
		sees_focus = function() return true end,
	}, { danger_limit = 2.0 })
	T.eq(best, nil)
end)

T.test("sightlines are probed only for the top-ranked candidates", function()
	local PO = load()
	-- Twelve candidates would cost twelve raycasts against a shared budget of
	-- eight per scan; the election must pre-rank on advantage and danger alone
	-- and spend sightline probes only on the few that could actually win.
	local candidates, probes = {}, 0
	for i = 1, 12 do candidates[i] = P(i * 100, 0) end
	PO.best_position(candidates, {
		danger = function() return 0 end,
		advantage = function(p) return p.x / 100 end,
		sees_focus = function() probes = probes + 1; return false end,
	}, { danger_limit = 2.0, probe_limit = 3 })
	T.truthy(probes <= 3, "no more than probe_limit sightline probes, got " .. probes)
end)

T.test("a sighted spot outside the probe set cannot win on an unprobed angle", function()
	local PO = load()
	-- The sightline bonus only exists among the probed subset: a low-advantage
	-- spot that happens to see the focus but never earns a probe must not win.
	local sighted = P(0, 0)
	local best = PO.best_position({ P(400, 0), P(300, 0), P(200, 0), P(100, 0), sighted }, {
		danger = function() return 0 end,
		advantage = function(p) return p.x / 100 end,
		sees_focus = function(p) return p == sighted end,
	}, { danger_limit = 2.0, probe_limit = 3 })
	T.truthy(best ~= sighted, "an unprobed sightline must count for nothing")
	T.eq(best.x, 400, "the best-ranked candidate must win among the blind")
end)

T.test("rank() orders acceptable candidates and drops hot ones", function()
	local PO = load()
	local a, b, hot = P(100, 0), P(200, 0), P(300, 0)
	local ranked = PO.rank({ a, b, hot }, {
		danger = function(p) return p.x == 300 and 5 or 0 end,
		advantage = function(p) return p.x / 100 end,
	}, { danger_limit = 2.0 })
	T.eq(#ranked, 2, "the hot candidate must be out of the contest entirely")
	T.eq(ranked[1].pos, b, "higher advantage must rank first")
	T.eq(ranked[2].pos, a)
end)

T.test("the descriptor is registered on the behaviour manager", function()
	load()
	local BH = _G.AutoLootBots.behavior
	T.truthy(BH._by_id["combat_position"], "combat_position must be registered")
	T.eq(BH._by_id["combat_position"].capability, "advanced_positioning")
	T.eq(BH._by_id["combat_position"].setting, "behavior_combat_position")
end)

T.test("the descriptor's enabled predicate fails CLOSED", function()
	load()
	local ALB = _G.AutoLootBots
	local desc = ALB.behavior._by_id["combat_position"]
	T.truthy(type(desc.enabled) == "function", "the descriptor needs its own gate")

	ALB.combat_ai = { serves = function() return true end }
	T.truthy(desc.enabled(), "a confirmed mandate must enable the behaviour")

	ALB.combat_ai = { serves = function() return false end }
	T.falsy(desc.enabled(), "an external owner must withdraw the behaviour")

	ALB.combat_ai = { serves = function() error("registry broken") end }
	T.falsy(desc.enabled(), "a broken lookup must read as no mandate")

	ALB.combat_ai = nil
	T.falsy(desc.enabled(), "no registry at all must read as no mandate")
end)

T.test("two bots electing the same spot are separated by the claims scratch", function()
	local PO = load()
	local ALB = _G.AutoLootBots
	local desc = ALB.behavior._by_id["combat_position"]

	local sent = {}
	ALB.behavior._reposition = function(_self, bot, pos, _opts)
		sent[bot:key()] = pos
		return true
	end
	local function bot(key)
		return { key = function() return key end, position = function() return P(0, 0) end }
	end

	local spot = P(500, 500)
	local ctx = { _firing = { b1 = spot, b2 = P(spot.x, spot.y, spot.z) } }
	T.truthy(desc.act(bot("b1"), ctx), "the first bot must take its spot")
	T.truthy(desc.act(bot("b2"), ctx), "the second bot must still get a destination")

	local gap = ALB.C.behavior_cover_gap or 300
	T.truthy(mvector3.distance(sent.b1, sent.b2) >= gap,
		"two bots must never be sent to the same firing position")

	-- Re-resolving must replace the bot's own claim, not flee from it.
	local first = sent.b1
	T.truthy(desc.act(bot("b1"), ctx))
	T.truthy(mvector3.distance(first, sent.b1) < 1,
		"a bot re-resolving in the same scan keeps its own spot")
end)
