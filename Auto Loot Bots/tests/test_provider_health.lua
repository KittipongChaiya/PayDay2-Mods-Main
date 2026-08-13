-- Auto Loot Bots :: unit tests for provider health monitoring (v5.7)
--
-- The guarantee under test is the one a player actually feels: a combat mod that
-- crashes, hangs or goes quiet must not take the crew with it. Within the
-- configured timeout, Auto Loot Bots has its bots back and its own behaviour on --
-- and nothing has been lost on the way.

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
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	mock.load("providers/health.lua")
	mock.load("providers/registry.lua")
	return _G.AutoLootBots
end

local function def(over)
	local d = { id = "ext", name = "External AI", api_version = 1,
		capabilities = { "engage", "retreat" } }
	for k, v in pairs(over or {}) do d[k] = v end
	return d
end

local function activate(ALB, d, t)
	t = t or 0
	ALB.combat_ai:register_provider(d)
	ALB.combat_ai:tick(t)
	ALB.combat_ai:heartbeat(d.id)
	ALB.combat_ai:tick(t + 0.4)
	return d
end

local S

--============================================================================
-- beats
--============================================================================

T.test("a provider that has never beaten is fresh until the timeout elapses", function()
	-- Otherwise a provider is declared dead in the same scan it registered, before
	-- it has had a single chance to speak.
	local ALB = load()
	T.truthy(ALB.provider_health:fresh("ext", 1, 6, 0))
	T.falsy(ALB.provider_health:fresh("ext", 7, 6, 0))
end)

T.test("a beat refreshes the clock", function()
	local ALB = load()
	ALB.provider_health:beat("ext", 10)
	T.truthy(ALB.provider_health:fresh("ext", 15, 6))
	T.falsy(ALB.provider_health:fresh("ext", 17, 6))
	T.eq(ALB.provider_health:beats("ext"), 1)
	T.eq(ALB.provider_health:silence("ext", 12), 2)
end)

T.test("the built-in provider is exempt from heartbeats", function()
	-- It is this mod's own code in this mod's own tick. A heartbeat from ourselves
	-- to ourselves measures nothing and can only fail spuriously.
	local ALB = load()
	T.truthy(ALB.provider_health:fresh("alb_builtin", 99999, 6))
end)

--============================================================================
-- silence revokes ownership
--============================================================================

T.test("silence past the timeout fails the provider and restores built-in behaviour", function()
	local ALB = load()
	S = ALB.provider_lifecycle.STATE
	activate(ALB, def())
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext")

	ALB.combat_ai:tick(20)    -- far past the 6s default with no beat
	T.eq(ALB.combat_ai:state_of("ext"), S.FAILED)
	T.truthy(ALB.combat_ai:serves("retreat"), "retreat must come home")
	T.eq(ALB.combat_ai:owner_of("engage"), "alb_builtin", "and engage returns to the built-in brain")
end)

T.test("the timeout is configurable", function()
	local ALB = load()
	S = ALB.provider_lifecycle.STATE
	ALB.settings.combat_heartbeat_timeout = 30
	activate(ALB, def())
	ALB.combat_ai:tick(20)
	T.eq(ALB.combat_ai:state_of("ext"), S.ACTIVE, "20s is within a 30s timeout")
	ALB.combat_ai:tick(40)
	T.eq(ALB.combat_ai:state_of("ext"), S.FAILED)
end)

T.test("revocation releases every suspension the provider was holding", function()
	-- The whole promise of the layer: a dead provider must not leave bots standing
	-- still with bags in their hands.
	local ALB = load()
	activate(ALB, def())
	ALB.suspension:request("botA", { provider = "ext", reason = "fight", now = 0 })
	ALB.suspension:request("botB", { provider = "ext", reason = "fight", now = 0 })
	T.eq(ALB.suspension:count(), 2)

	ALB.combat_ai:tick(20)
	T.eq(ALB.suspension:count(), 0, "a failed provider's holds must all be released")
	T.falsy(ALB.suspension:is_suspended("botA"))
	T.falsy(ALB.suspension:is_suspended("botB"))
end)

T.test("revocation leaves another requester's holds alone", function()
	local ALB = load()
	activate(ALB, def())
	ALB.suspension:request("botA", { provider = "ext", now = 0 })
	ALB.suspension:request("botB", { provider = "something_else", now = 0 })
	ALB.combat_ai:tick(20)
	T.falsy(ALB.suspension:is_suspended("botA"))
	T.truthy(ALB.suspension:is_suspended("botB"), "only the failed provider's holds go")
end)

T.test("revocation is announced and the callback is fired", function()
	local ALB = load()
	local revoked, seen = nil, {}
	ALB.events:subscribe(ALB.provider_contract.EVENT.PROVIDER_REVOKED, "test",
		function(d) seen[#seen + 1] = d end)
	activate(ALB, def({ on_revoke = function(reason) revoked = reason end }))
	ALB.combat_ai:tick(20)
	T.eq(#seen, 1)
	T.eq(seen[1].reason, "heartbeat_timeout")
	T.eq(revoked, "heartbeat_timeout", "the provider must be told it lost control")
end)

T.test("a provider that comes back serves probation before owning anything again", function()
	-- Without this, an intermittently-failing mod takes and loses combat every few
	-- seconds and bots flip between two brains mid-fight.
	local ALB = load()
	S = ALB.provider_lifecycle.STATE
	activate(ALB, def())
	ALB.combat_ai:tick(20)
	T.eq(ALB.combat_ai:state_of("ext"), S.FAILED)

	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(20.4)
	T.eq(ALB.combat_ai:state_of("ext"), S.RECOVERING)
	T.truthy(ALB.combat_ai:serves("retreat"), "still ours during probation")

	for i = 1, 3 do
		ALB.combat_ai:heartbeat("ext")
		ALB.combat_ai:tick(20.4 + i)
	end
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext", "probation served, ownership returns")
end)

--============================================================================
-- strikes
--============================================================================

T.test("a throwing callback is a strike, and enough strikes fail the provider", function()
	local ALB = load()
	S = ALB.provider_lifecycle.STATE
	local d = def({ is_busy = function() error("boom") end })
	activate(ALB, d)
	for _ = 1, 3 do ALB.provider_health:call(d, "is_busy") end
	T.eq(ALB.provider_health:strikes("ext"), 3)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
	T.eq(ALB.combat_ai:state_of("ext"), S.FAILED,
		"a mod that errors every time we call it is broken even while it beats")
end)

T.test("a working call clears the strike count", function()
	-- Consecutive failure is what matters: one bad frame during a level transition
	-- should not condemn a mod that works the rest of the time.
	local ALB = load()
	local fails = true
	local d = def({ is_busy = function()
		if fails then error("boom") end
		return false
	end })
	ALB.provider_health:call(d, "is_busy")
	ALB.provider_health:call(d, "is_busy")
	T.eq(ALB.provider_health:strikes("ext"), 2)
	fails = false
	ALB.provider_health:call(d, "is_busy")
	T.eq(ALB.provider_health:strikes("ext"), 0)
end)

T.test("call reports success and the callback's value", function()
	local ALB = load()
	local ok, res = ALB.provider_health:call(def({ is_busy = function() return true end }), "is_busy")
	T.truthy(ok)
	T.truthy(res)
end)

T.test("an absent callback is allowed, not a strike", function()
	-- Every callback is optional. A provider that implements none of them is a
	-- perfectly valid provider that simply does not want to be told anything.
	local ALB = load()
	local ok, res = ALB.provider_health:call(def(), "on_suspend")
	T.truthy(ok)
	T.eq(res, nil)
	T.eq(ALB.provider_health:strikes("ext"), 0)
end)

T.test("calling into junk never raises", function()
	local ALB = load()
	T.falsy((ALB.provider_health:call(nil, "on_suspend")))
	T.falsy((ALB.provider_health:call("not a table", "on_suspend")))
end)

--============================================================================
-- violations
--============================================================================

T.test("a recorded violation fails the provider", function()
	local ALB = load()
	S = ALB.provider_lifecycle.STATE
	activate(ALB, def())
	ALB.provider_health:violate("ext", "held a bot for six minutes")
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
	T.eq(ALB.combat_ai:state_of("ext"), S.FAILED)
	T.truthy(ALB.combat_ai:serves("retreat"))
end)

T.test("a violation stands until cleared", function()
	local ALB = load()
	ALB.provider_health:violate("ext", "breach")
	T.eq(ALB.provider_health:violation("ext"), "breach")
	ALB.provider_health:clear_violation("ext")
	T.eq(ALB.provider_health:violation("ext"), nil)
end)

T.test("re-registering clears strikes and violations", function()
	-- Whatever the previous definition did wrong should not be held against a new
	-- one; a mod reloading itself is a legitimate thing to do.
	local ALB = load()
	ALB.provider_health:violate("ext", "breach")
	ALB.provider_health:strike("ext")
	ALB.combat_ai:register_provider(def())
	T.eq(ALB.provider_health:violation("ext"), nil)
	T.eq(ALB.provider_health:strikes("ext"), 0)
end)

--============================================================================
-- per-capability health
--============================================================================

T.test("capabilities are healthy unless the provider says otherwise", function()
	local ALB = load()
	T.eq(ALB.provider_health:capability_health("ext", "engage"), "ok")
	ALB.provider_health:beat("ext", 0, { capabilities = { engage = "degraded" } })
	T.eq(ALB.provider_health:capability_health("ext", "engage"), "degraded")
	T.falsy(ALB.provider_health:capability_ok("ext", "engage"))
	T.truthy(ALB.provider_health:capability_ok("ext", "retreat"), "unmentioned means fine")
end)

T.test("failing a provider drops its stale capability reports", function()
	-- Health from before a crash says nothing about what the mod can do now.
	local ALB = load()
	ALB.provider_health:beat("ext", 0, { capabilities = { engage = "degraded" } })
	ALB.provider_health:note_failure("ext")
	T.eq(ALB.provider_health:capability_health("ext", "engage"), "ok")
	T.eq(ALB.provider_health:clean_beats("ext"), 0)
end)

--============================================================================
-- teardown
--============================================================================

T.test("unregistering forgets the provider's record", function()
	local ALB = load()
	activate(ALB, def())
	ALB.combat_ai:unregister("ext", "test")
	T.eq(ALB.provider_health:beats("ext"), 0)
	T.eq(ALB.combat_ai:count(), 0)
	T.truthy(ALB.combat_ai:serves("retreat"))
end)

T.test("unregistering releases whatever the provider was holding", function()
	local ALB = load()
	activate(ALB, def())
	ALB.suspension:request("botA", { provider = "ext", now = 0 })
	ALB.combat_ai:unregister("ext", "test")
	T.falsy(ALB.suspension:is_suspended("botA"))
end)

T.test("a heist ending retires every external provider", function()
	local ALB = load()
	activate(ALB, def())
	ALB.suspension:request("botA", { provider = "ext", now = 0 })
	ALB.combat_ai:on_stop()
	T.eq(ALB.combat_ai:count(), 0)
	T.falsy(ALB.suspension:is_suspended("botA"))
	T.truthy(ALB.combat_ai:serves("retreat"))
end)

T.test("status reports plain rows", function()
	local ALB = load()
	ALB.provider_health:beat("ext", 5)
	ALB.provider_health:strike("ext")
	local rows = ALB.provider_health:status(9)
	T.eq(#rows, 1)
	T.eq(rows[1].provider, "ext")
	T.eq(rows[1].silence, 4)
	T.eq(rows[1].strikes, 1)
end)
