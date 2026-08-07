-- Auto Loot Bots :: unit tests for ECM coverage/chaining logic (v4)
--
-- Pure scheduling: given the expiry times of the ECMs currently active, decide
-- whether to place another so stealth coverage stays continuous -- without stacking
-- redundant jammers (wasted overlapping duration). The spawn adapter itself
-- (ECMJammerBase.spawn) is feature-detected and validated in-game, not here.
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("ecm.lua")
	return _G.AutoLootBots.ecm
end

local OPTS = { max_active = 2, lead = 5 }

T.test("active_count counts only unexpired ECMs", function()
	local E = load()
	T.eq(E.active_count({ 3, 10, 20 }, 5), 2)   -- expiry 3 already passed at now=5
	T.eq(E.active_count({}, 5), 0)
end)

T.test("covered_until is the latest future expiry, or now if none", function()
	local E = load()
	T.eq(E.covered_until({ 8, 20, 12 }, 5), 20)
	T.eq(E.covered_until({ 1, 2 }, 5), 5)        -- all expired -> now
end)

T.test("should_place is true when there is no coverage at all", function()
	local E = load()
	T.truthy(E.should_place({}, 10, OPTS))
	T.truthy(E.should_place({ 4 }, 10, OPTS))    -- only an expired one
end)

T.test("should_place is false while coverage has plenty of time left", function()
	local E = load()
	T.falsy(E.should_place({ 30 }, 10, OPTS))    -- 20s of coverage, lead is 5
end)

T.test("should_place is true when coverage is about to lapse (chain)", function()
	local E = load()
	T.truthy(E.should_place({ 13 }, 10, OPTS))   -- only 3s left (<= lead 5) -> chain
end)

T.test("should_place is false at max_active (avoid stacking redundant jammers)", function()
	local E = load()
	-- two active, one about to lapse -- but we're already at the cap, so hold
	T.falsy(E.should_place({ 12, 40 }, 10, OPTS))
end)

--== manager + task type =====================================================

local function load_mgr(stealth)
	_G.ECMJammerBase = nil
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua")
	mock.load("core/blackboard.lua")
	mock.load("core/capabilities.lua")
	mock.load("net/sync.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	mock.load("ecm.lua")
	mock.load("core/events.lua"); mock.load("core/registry.lua")
	mock.load("sensors.lua")
	mock.load("interaction/fsm.lua")
	mock.load("managers/interaction.lua")
	mock.load("managers/ecm.lua")
	local ALB = _G.AutoLootBots
	local whisper = stealth ~= false
	_G.managers.groupai = { state = function()
		return { whisper_mode = function() return whisper end }
	end }
	return ALB
end

local function enable_ecm(ALB)
	_G.ECMJammerBase = { spawn = function() end }
	ALB.capabilities:detect()
	ALB.settings.ecm_management = true
end

T.test("manager records ECM expiries and prunes lapsed ones", function()
	local ALB = load_mgr()
	local M = ALB.ecm_manager
	M:record(10); M:record(30)
	local e = M:expiries(20)
	T.eq(#e, 1)
	T.eq(e[1], 30)
end)

T.test("ecm_deploy offers a placement in stealth when coverage is needed", function()
	local ALB = load_mgr(true)
	enable_ecm(ALB)
	local def = ALB.interaction:definition("ecm_deploy")
	T.truthy(def.enabled(), "the definition must be gated on the setting + capability")
	local found = def.discover({ t = 0 })            -- no ECMs up yet -> should place
	T.eq(#found, 1)
	T.eq(found[1].key, "ecm_slot", "a singleton slot the driver claims")
	T.truthy(def.in_place, "the bot deploys where it stands; no travel phase")
end)

T.test("no ecm placement when the ecm_control capability is unsupported", function()
	local ALB = load_mgr(true)
	ALB.settings.ecm_management = true
	ALB.capabilities:detect()                        -- ECMJammerBase absent
	T.falsy(ALB.interaction:definition("ecm_deploy").enabled())
end)

T.test("no ecm placement when the module is disabled", function()
	local ALB = load_mgr(true)
	enable_ecm(ALB)
	ALB.settings.ecm_management = false
	T.eq(#ALB.tasks:candidates({ t = 0 }), 0)
end)

T.test("no ecm placement in loud (chaining is a stealth concern)", function()
	local ALB = load_mgr(false)                      -- not whisper mode
	enable_ecm(ALB)
	T.eq(#ALB.tasks:candidates({ t = 0 }), 0)
end)

T.test("no ecm placement while coverage is still plentiful", function()
	local ALB = load_mgr(true)
	enable_ecm(ALB)
	ALB.ecm_manager:record(100)                      -- long coverage already up
	T.eq(#ALB.tasks:candidates({ t = 0 }), 0)
end)
