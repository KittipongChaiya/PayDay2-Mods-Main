-- Auto Loot Bots :: unit tests for the threat-assessment manager (v4)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local OPTS = {
	radius = 2000,
	weights = { tank = 5, spooc = 4, taser = 4, sniper = 4, shield = 2, medic = 2 },
	default = 1,
}

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	-- v5.7: the threat manager classifies through the danger authority, so the
	-- authority is now part of its dependency set rather than a separate concern.
	mock.load("intel/danger.lua")
	mock.load("managers/threat.lua")
	return _G.AutoLootBots
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end

-- Fake enemy criminal unit as managers.enemy:all_enemies() would expose it.
local function enemy_unit(ttype, x, y)
	return {
		_alive = true,
		position = function() return _G.Vector3(x, y or 0, 0) end,
		base = function() return { _tweak_table = ttype } end,
	}
end

--== pure scoring ===========================================================

T.test("special_weight ranks dangerous specials above ordinary cops", function()
	local ALB = load()
	local TH = ALB.threat
	T.truthy(TH.special_weight("tank", OPTS) > TH.special_weight("cop", OPTS))
	T.eq(TH.special_weight("cop", OPTS), 1)     -- unknown type -> default
	T.eq(TH.special_weight("taser", OPTS), 4)
end)

T.test("point_danger is zero with no enemies", function()
	local ALB = load()
	T.eq(ALB.threat.point_danger(P(0, 0), {}, OPTS), 0)
end)

T.test("point_danger falls off linearly with distance and is zero past the radius", function()
	local ALB = load()
	local TH = ALB.threat
	local at_zero = TH.point_danger(P(0, 0), { { pos = P(0, 0), type = "cop" } }, OPTS)
	local at_half = TH.point_danger(P(0, 0), { { pos = P(1000, 0), type = "cop" } }, OPTS)
	local past = TH.point_danger(P(0, 0), { { pos = P(2500, 0), type = "cop" } }, OPTS)
	T.near(at_zero, 1.0, 1e-9)
	T.near(at_half, 0.5, 1e-9)
	T.eq(past, 0)
end)

T.test("point_danger weights specials heavier and sums contributors", function()
	local ALB = load()
	local TH = ALB.threat
	local d = TH.point_danger(P(0, 0), {
		{ pos = P(1000, 0), type = "tank" },   -- 5 * 0.5 = 2.5
		{ pos = P(1000, 0), type = "cop" },    -- 1 * 0.5 = 0.5
	}, OPTS)
	T.near(d, 3.0, 1e-9)
end)

T.test("intensity sums weighted enemies", function()
	local ALB = load()
	local TH = ALB.threat
	local i = TH.compute_intensity({
		{ type = "tank" }, { type = "cop" }, { type = "cop" },  -- 5 + 1 + 1 = 7
	}, OPTS)
	T.eq(i, 7)
end)

T.test("classify maps a score to a level by ascending thresholds", function()
	local ALB = load()
	local TH = ALB.threat
	local th = { low = 2, medium = 8, high = 16 }
	T.eq(TH.classify(0, th), "safe")
	T.eq(TH.classify(3, th), "low")
	T.eq(TH.classify(10, th), "medium")
	T.eq(TH.classify(20, th), "high")
end)

T.test("nearest_safe returns the least-dangerous point", function()
	local ALB = load()
	local TH = ALB.threat
	local enemies = { { pos = P(0, 0), type = "tank" } }
	local best = TH.nearest_safe({ P(100, 0), P(1900, 0) }, enemies, OPTS)
	T.eq(best.x, 1900)  -- farther from the tank
end)

--== manager (enemy enumeration is feature-detected + guarded) ================

T.test("tick reads enemies, computes intensity/level, and publishes to the blackboard", function()
	local ALB = load()
	_G.managers.enemy = {
		all_enemies = function()
			return {
				k1 = { unit = enemy_unit("tank", 100, 0) },
				k2 = { unit = enemy_unit("cop", 5000, 0) },
			}
		end,
	}
	ALB.threat:tick(0)
	T.eq(ALB.threat:intensity(), 6)                 -- tank 5 + cop 1
	T.eq(ALB.threat:level(), "low")                 -- 6 in [2,8)
	T.eq(#ALB.threat:specials(), 1)                 -- only the tank
	T.truthy(ALB.threat:danger_at(P(100, 0)) > 0)   -- near the tank
	T.eq(ALB.blackboard:get("threat_level"), "low")
	T.eq(ALB.blackboard:get("threat_intensity"), 6)
end)

T.test("tick fails safe when the enemy enumeration API is absent", function()
	local ALB = load()
	-- no managers.enemy at all
	ALB.threat:tick(0)
	T.eq(ALB.threat:intensity(), 0)
	T.eq(ALB.threat:level(), "safe")
	T.eq(#ALB.threat:specials(), 0)
end)

T.test("tick does nothing when threat assessment is disabled", function()
	local ALB = load()
	_G.managers.enemy = { all_enemies = function() return { k1 = { unit = enemy_unit("tank", 0, 0) } } end }
	ALB.settings.threat_enabled = false
	ALB.threat:tick(0)
	T.eq(ALB.threat:intensity(), 0)
end)

T.test("disabling threat mid-session resets to safe and clears the blackboard", function()
	local ALB = load()
	_G.managers.enemy = { all_enemies = function()
		return {
			k1 = { unit = enemy_unit("tank", 0, 0) }, k2 = { unit = enemy_unit("tank", 50, 0) },
			k3 = { unit = enemy_unit("tank", 80, 0) }, k4 = { unit = enemy_unit("tank", 120, 0) },
		}
	end }
	ALB.threat:tick(0)
	T.eq(ALB.threat:level(), "high")               -- 4 tanks = intensity 20 -> high
	ALB.settings.threat_enabled = false
	ALB.threat:tick(1)                             -- first tick after disabling
	T.eq(ALB.threat:level(), "safe")
	T.eq(ALB.threat:intensity(), 0)
	T.eq(ALB.blackboard:get("threat_level"), "safe")
	T.eq(ALB.blackboard:get("threat_intensity"), 0)
end)
