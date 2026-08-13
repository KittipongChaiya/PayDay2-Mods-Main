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

T.test("the descriptor is registered on the behaviour manager", function()
	load()
	local BH = _G.AutoLootBots.behavior
	T.truthy(BH._by_id["combat_position"], "combat_position must be registered")
	T.eq(BH._by_id["combat_position"].capability, "advanced_positioning")
	T.eq(BH._by_id["combat_position"].setting, "behavior_combat_position")
end)
