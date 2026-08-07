-- Auto Loot Bots :: unit tests for the behaviour manager's utility selector

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("managers/behavior.lua")

local ALB = _G.AutoLootBots
local BH = ALB.behavior

-- Descriptor helpers (utility/can_run are trivial for pure selection tests).
local function b(id, util, opts)
	opts = opts or {}
	return {
		id = id,
		setting = opts.setting,
		passive = opts.passive,
		can_run = opts.can_run,
		utility = function() return util end,
	}
end

T.test("select picks the highest-utility behaviour", function()
	local chosen = BH.select({ b("a", 10), b("b", 40), b("c", 20) }, nil, {}, nil, {})
	T.eq(chosen.id, "b")
end)

T.test("select ignores zero/negative utility", function()
	local chosen = BH.select({ b("a", 0), b("b", 0) }, nil, {}, nil, {})
	T.eq(chosen, nil)
end)

T.test("select excludes behaviours whose can_run is false", function()
	local list = { b("a", 50, { can_run = function() return false end }), b("b", 10) }
	T.eq(BH.select(list, nil, {}, nil, {}).id, "b")
end)

T.test("select excludes behaviours disabled by their setting", function()
	ALB.settings.behavior_escort = false
	local list = { b("escort", 50, { setting = "behavior_escort" }), b("wait", 5) }
	T.eq(BH.select(list, nil, {}, nil, {}).id, "wait")
	ALB.settings.behavior_escort = true
	T.eq(BH.select(list, nil, {}, nil, {}).id, "escort")
	ALB.settings.behavior_escort = false
end)

T.test("hysteresis keeps the current behaviour against a marginal rival", function()
	local list = { b("stay", 30), b("switch", 33) }
	-- current = stay; 30 * 1.25 = 37.5 > 33, so it holds
	T.eq(BH.select(list, nil, {}, { id = "stay" }, { hysteresis = 1.25 }).id, "stay")
end)

T.test("hysteresis still yields to a clearly better behaviour", function()
	local list = { b("stay", 30), b("switch", 50) }
	-- 30 * 1.25 = 37.5 < 50, so it switches
	T.eq(BH.select(list, nil, {}, { id = "stay" }, { hysteresis = 1.25 }).id, "switch")
end)

T.test("passive flag is carried on the chosen descriptor", function()
	local chosen = BH.select({ b("carry_loot", 100, { passive = true }) }, nil, {}, nil, {})
	T.truthy(chosen.passive)
end)

T.test("real behaviours registered: loot/revive outrank tactical roles", function()
	-- carry_loot (100) and revive (90) are registered by behaviors/core.lua.
	mock.load("sensors.lua")
	mock.load("nav.lua")
	mock.load("priorities.lua")
	mock.load("behaviors/core.lua")
	mock.load("behaviors/tactical.lua")
	-- With loot work present, carry_loot must win regardless of tactical toggles.
	ALB.settings.behavior_assist_combat = true
	local ctx = { has_loot_work = true, loud = true, downed = {}, allies = {}, players = {}, stuck_positions = {} }
	local fake_bot = { position = function() return _G.Vector3(0, 0, 0) end, key = function() return "k" end }
	local chosen = BH.select(BH._behaviors, fake_bot, ctx, nil, {})
	T.eq(chosen.id, "carry_loot")
	ALB.settings.behavior_assist_combat = false
end)
