-- Auto Loot Bots :: unit tests for the combat bridge (v5.7)
--
-- The bridge is where delegation actually happens, so the tests here are about
-- the shape of the handover rather than about any one calculation:
--
--   * nothing is ever suspended unless a provider owns `engage` -- that is what
--     makes a stock install identical to v5.6;
--   * the provider gets first refusal, and is answered as "no" if it throws;
--   * resuming needs BOTH a lower danger threshold and a delay, so a bot on the
--     boundary does not start and stop hauling several times a second;
--   * a provider that sits on a bot forever loses it, and is marked for it.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("intel/danger.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	mock.load("providers/health.lua")
	mock.load("providers/registry.lua")
	mock.load("providers/bridge.lua")
	return _G.AutoLootBots
end

local function bot(name)
	local key = mock.opaque_key(name)
	return {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(0, 0, 0) end,
		movement = function() return { carrying_bag = function() return false end } end,
		character_damage = function() return {} end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function() end,
			objective = function() return nil end,
		} end,
	}
end

-- Danger is a single number the whole map returns, so a test can say "it is
-- dangerous now" and "it is calm now" without modelling positions.
local function set_danger(ALB, value)
	ALB.threat = { danger_at = function() return value end,
		level = function() return value >= 8 and "high" or "safe" end,
		intensity = function() return value end }
end

local function with_provider(ALB, over, bots)
	local d = { id = "ext", name = "External AI", api_version = 1,
		capabilities = { "engage" } }
	for k, v in pairs(over or {}) do d[k] = v end
	ALB.bots.all_bots = function() return bots or {} end
	ALB.combat_ai:register_provider(d)
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(0.4)
	return d
end

--============================================================================
-- the pure policy
--============================================================================

T.test("suspension triggers at or above the threshold", function()
	local ALB = load()
	T.falsy(ALB.combat_bridge.should_suspend(2.4, 2.5))
	T.truthy(ALB.combat_bridge.should_suspend(2.5, 2.5))
	T.truthy(ALB.combat_bridge.should_suspend(9, 2.5))
end)

T.test("resuming needs both a lower threshold and a delay", function()
	-- One threshold would have a bot on the boundary start and stop hauling
	-- several times a second, which looks worse than either state.
	local ALB = load()
	local BR = ALB.combat_bridge
	T.falsy(BR.should_resume(2.0, 1.2, 99, 2), "still too dangerous")
	T.falsy(BR.should_resume(1.0, 1.2, 1, 2), "calm, but not for long enough")
	T.truthy(BR.should_resume(1.0, 1.2, 2, 2))
end)

T.test("held_too_long is off when no limit is configured", function()
	local ALB = load()
	T.falsy(ALB.combat_bridge.held_too_long(9999, 0))
	T.falsy(ALB.combat_bridge.held_too_long(9999, nil))
	T.truthy(ALB.combat_bridge.held_too_long(31, 30))
end)

--============================================================================
-- INVARIANT: no provider means no suspension
--============================================================================

T.test("INVARIANT: with no provider registered nothing is ever suspended", function()
	-- The stock install. However dangerous the map gets, the loot flow is
	-- untouched, because there is nobody to hand a bot to.
	local ALB = load()
	local b = bot("A")
	ALB.bots.all_bots = function() return { b } end
	set_danger(ALB, 99)
	for i = 1, 20 do ALB.combat_bridge:tick(i) end
	T.eq(ALB.suspension:count(), 0)
	T.eq(ALB.combat_bridge:held_count(), 0)
	T.truthy(ALB.bots.can_take_new_job(b), "the bot must still be available for loot")
end)

T.test("a provider that does not own engage suspends nothing", function()
	-- Owning `retreat` means "I decide how to get out of trouble", not "hand me
	-- your bots". Only ownership of engage means somebody is doing the fighting.
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, { capabilities = { "retreat" } }, { b })
	set_danger(ALB, 99)
	for i = 1, 10 do ALB.combat_bridge:tick(i) end
	T.eq(ALB.suspension:count(), 0)
end)

T.test("switching suspension off leaves the loot flow alone", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	ALB.settings.combat_suspend_logistics = false
	set_danger(ALB, 99)
	for i = 1, 10 do ALB.combat_bridge:tick(i) end
	T.eq(ALB.suspension:count(), 0)
end)

--============================================================================
-- handing over
--============================================================================

T.test("danger hands a bot to the combat provider", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(b:key()))
	T.falsy(ALB.bots.can_take_new_job(b), "a delegated bot must leave the loot pool")
	T.eq(ALB.combat_bridge:held_count(), 1)
end)

T.test("the provider is told what it interrupted", function()
	local ALB = load()
	local b = bot("A")
	local seen = nil
	with_provider(ALB, { on_suspend = function(_u, point) seen = point end }, { b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(seen, "on_suspend must be called")
	T.eq(seen.kind, "idle", "with no loot job, the resume point is idle")
end)

T.test("a provider gets first refusal through wants_control", function()
	local ALB = load()
	local b = bot("A")
	local asked = false
	with_provider(ALB, { wants_control = function() asked = true; return false end }, { b })
	set_danger(ALB, 99)
	ALB.combat_bridge:tick(1)
	T.truthy(asked, "the provider should have been asked")
	T.eq(ALB.suspension:count(), 0, "it said no, so nothing was taken")
end)

T.test("wants_control can take a bot the danger policy would have left alone", function()
	-- It knows things Auto Loot Bots cannot -- that this bot is about to be
	-- flanked, say -- so its answer wins in both directions.
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, { wants_control = function() return true end }, { b })
	set_danger(ALB, 0)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(b:key()))
end)

T.test("a provider that throws from wants_control is answered no, and takes a strike", function()
	-- A provider we cannot ask is not one we should hand a bot to.
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, { wants_control = function() error("boom") end }, { b })
	set_danger(ALB, 99)
	ALB.combat_bridge:tick(1)
	T.eq(ALB.suspension:count(), 0)
	T.truthy(ALB.provider_health:strikes("ext") > 0)
end)

--============================================================================
-- taking back
--============================================================================

T.test("calm returns the bot after the delay", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(b:key()))

	set_danger(ALB, 0)
	ALB.combat_bridge:tick(2)
	T.truthy(ALB.suspension:is_suspended(b:key()), "the delay has not been served")
	ALB.combat_bridge:tick(4.5)
	T.falsy(ALB.suspension:is_suspended(b:key()))
	T.truthy(ALB.bots.can_take_new_job(b), "and it is back in the loot pool")
end)

T.test("the provider is told when its bot goes back to work", function()
	local ALB = load()
	local b = bot("A")
	local resumed = false
	with_provider(ALB, { on_resume = function() resumed = true end }, { b })
	set_danger(ALB, 9); ALB.combat_bridge:tick(1)
	set_danger(ALB, 0); ALB.combat_bridge:tick(2); ALB.combat_bridge:tick(5)
	T.truthy(resumed)
end)

T.test("danger flaring again restarts the calm clock", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 9); ALB.combat_bridge:tick(1)
	set_danger(ALB, 0); ALB.combat_bridge:tick(2)
	set_danger(ALB, 9); ALB.combat_bridge:tick(2.5)
	set_danger(ALB, 0); ALB.combat_bridge:tick(3)
	ALB.combat_bridge:tick(4)
	T.truthy(ALB.suspension:is_suspended(b:key()),
		"the delay must be served from the LAST flare, not the first calm")
	ALB.combat_bridge:tick(5.5)
	T.falsy(ALB.suspension:is_suspended(b:key()))
end)

T.test("a busy provider blocks the resume however calm it looks", function()
	-- It knows about the fight it is in and the danger field does not.
	local ALB = load()
	local b = bot("A")
	local busy = true
	with_provider(ALB, { is_busy = function() return busy end }, { b })
	set_danger(ALB, 9); ALB.combat_bridge:tick(1)
	set_danger(ALB, 0)
	for i = 2, 10 do ALB.combat_bridge:tick(i) end
	T.truthy(ALB.suspension:is_suspended(b:key()), "still busy, so still suspended")
	busy = false
	ALB.combat_bridge:tick(11); ALB.combat_bridge:tick(14)
	T.falsy(ALB.suspension:is_suspended(b:key()))
end)

--============================================================================
-- the provider going away
--============================================================================

T.test("a provider that stops beating loses its bots within the timeout", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(b:key()))

	-- No heartbeat, and past the 6s default.
	ALB.combat_ai:tick(20)
	ALB.combat_bridge:tick(20)
	T.falsy(ALB.suspension:is_suspended(b:key()),
		"a dead provider must not keep hold of a bot")
	T.eq(ALB.combat_bridge:held_count(), 0)
	T.truthy(ALB.bots.can_take_new_job(b))
end)

T.test("unregistering mid-fight returns every bot at once", function()
	local ALB = load()
	local a, b = bot("A"), bot("B")
	with_provider(ALB, nil, { a, b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.eq(ALB.combat_bridge:held_count(), 2)

	ALB.combat_ai:unregister("ext", "mod unloaded")
	ALB.combat_bridge:tick(2)
	T.eq(ALB.suspension:count(), 0)
	T.eq(ALB.combat_bridge:held_count(), 0)
end)

T.test("a provider holding a bot far too long loses it and is marked for it", function()
	-- There is no fight that lasts this long, and the bot is doing nothing while
	-- its bag goes nowhere.
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 99)                 -- permanently dangerous: never resumes on calm
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(b:key()))

	ALB.combat_bridge:tick(1 + (ALB.C.combat_hold_max + 1))
	T.falsy(ALB.suspension:is_suspended(b:key()), "the bot must be taken back")
	T.truthy(ALB.provider_health:violation("ext"), "and the breach recorded")

	-- The violation then fails the provider through the ordinary lifecycle.
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(40)
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.FAILED)
end)

T.test("stopping the manager releases everything it was holding", function()
	local ALB = load()
	local b = bot("A")
	with_provider(ALB, nil, { b })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	ALB.combat_bridge:on_stop()
	T.eq(ALB.suspension:count(), 0)
	T.eq(ALB.combat_bridge:held_count(), 0)
end)

T.test("describe says whether anything is delegated", function()
	local ALB = load()
	T.truthy(ALB.combat_bridge:describe():find("no combat provider", 1, true))
	with_provider(ALB, nil, {})
	T.truthy(ALB.combat_bridge:describe():find("ext", 1, true))
end)

--============================================================================
-- capability negotiation, end to end
--============================================================================

local function behaviour_stack()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("intel/danger.lua")
	mock.load("nav/placement.lua")
	mock.load("survival/safety.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	mock.load("providers/health.lua")
	mock.load("providers/registry.lua")
	mock.load("managers/behavior.lua")
	mock.load("survival/behaviors.lua")
	mock.load("providers/deprecated.lua")
	return _G.AutoLootBots
end

local function claim(ALB, capabilities)
	ALB.combat_ai:register_provider({ id = "ext", name = "External AI",
		api_version = 1, capabilities = capabilities })
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(0.4)
end

T.test("an engage-only provider leaves both survival behaviours running", function()
	-- The requirement that is easiest to lose and most expensive to lose: "a combat
	-- AI is present, so stand down" would have bots standing in the open.
	local ALB = behaviour_stack()
	claim(ALB, { "engage", "target_selection" })
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.hold_cover))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.regroup))
end)

T.test("a retreat provider silences hold_cover and nothing else", function()
	local ALB = behaviour_stack()
	claim(ALB, { "retreat" })
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.hold_cover))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.regroup),
		"regrouping was not claimed and must keep working")
end)

T.test("a regroup provider silences regroup and nothing else", function()
	local ALB = behaviour_stack()
	claim(ALB, { "regroup" })
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.regroup))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.hold_cover))
end)

T.test("a provider claiming assist makes the deprecated behaviour unreachable", function()
	local ALB = behaviour_stack()
	ALB.settings.behavior_assist_combat = true
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.assist_combat),
		"it should work while nobody else claims it")
	claim(ALB, { "assist" })
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.assist_combat),
		"withdrawn, not merely outranked")
end)

T.test("the deprecated category can be switched off in one place", function()
	local ALB = behaviour_stack()
	ALB.settings.behavior_assist_combat = true
	ALB.settings.behavior_escort = true
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.assist_combat))
	ALB.settings.legacy_combat_assist = false
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.assist_combat))
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.escort_player))
end)

T.test("the deprecated behaviours keep their own settings and stay off by default", function()
	-- Backward compatibility: a player who never switched them on sees nothing new,
	-- and one who did keeps what they had.
	local ALB = behaviour_stack()
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.assist_combat))
	T.falsy(ALB.behavior._enabled(ALB.behavior._by_id.escort_player))
	T.truthy(ALB.settings.legacy_combat_assist,
		"the category gate itself defaults on, so upgrading changes nothing")
end)

T.test("with no provider at all, every built-in behaviour is available", function()
	local ALB = behaviour_stack()
	ALB.settings.behavior_assist_combat = true
	ALB.settings.behavior_escort = true
	ALB.combat_ai:tick(0)
	for _, id in ipairs({ "hold_cover", "regroup", "assist_combat", "escort_player" }) do
		T.truthy(ALB.behavior._enabled(ALB.behavior._by_id[id]), id .. " should be available")
	end
end)
