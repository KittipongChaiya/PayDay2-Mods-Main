-- Auto Loot Bots :: unit tests for the combat provider registry (v5.7)
--
-- Two properties matter more than the rest.
--
-- GRANULARITY. A provider that owns `engage` must not switch off survival. This is
-- the requirement most easily lost in a refactor -- it is very natural to write
-- "if an external combat AI is present, stand down" -- and losing it means bots
-- stand in the open while some other mod decides how to shoot.
--
-- NO GAPS. The ownership map is a lookup with the built-in provider as the default
-- value, not a list of overrides. A capability nobody claims therefore cannot fall
-- through, because there is nothing to fall through.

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
	local d = {
		id = "ext", name = "External AI", api_version = 1,
		capabilities = { "engage" },
	}
	for k, v in pairs(over or {}) do d[k] = v end
	return d
end

-- Register, beat, and settle the lifecycle so the provider is genuinely active.
local function activate(ALB, d, t)
	t = t or 0
	ALB.combat_ai:register_provider(d)
	ALB.combat_ai:tick(t)
	ALB.combat_ai:heartbeat(d.id)
	ALB.combat_ai:tick(t + 0.4)
	return d
end

local BUILTIN = "alb_builtin"

--============================================================================
-- registration
--============================================================================

T.test("a valid provider registers", function()
	local ALB = load()
	T.truthy(ALB.combat_ai:register_provider(def()))
	T.eq(ALB.combat_ai:count(), 1)
	T.truthy(ALB.combat_ai:provider("ext"))
end)

T.test("an invalid provider is refused outright", function()
	-- Nothing half-registers: a partial provider would fail later, somewhere else.
	local ALB = load()
	T.eq(ALB.combat_ai:register_provider(def({ capabilities = { "teleport" } })), nil)
	T.eq(ALB.combat_ai:register_provider(def({ api_version = 99 })), nil)
	T.eq(ALB.combat_ai:register_provider(
		{ name = "No Id", api_version = 1, capabilities = { "engage" } }), nil)
	T.eq(ALB.combat_ai:register_provider("nonsense"), nil)
	T.eq(ALB.combat_ai:count(), 0)
end)

T.test("an unknown capability is rejected and logged", function()
	local ALB = load()
	ALB.settings.log_level = 3
	ALB.logger:configure()
	mock.clear_log()
	ALB.combat_ai:register_provider(def({ capabilities = { "mind_control" } }))
	local named = false
	for _, line in ipairs(mock.log_lines()) do
		if line:find("mind_control", 1, true) then named = true end
	end
	T.truthy(named, "the log must name the offending capability")
end)

T.test("re-registering the same id replaces rather than stacks", function()
	local ALB = load()
	ALB.combat_ai:register_provider(def({ capabilities = { "engage" } }))
	ALB.combat_ai:register_provider(def({ capabilities = { "retreat" } }))
	T.eq(ALB.combat_ai:count(), 1)
	ALB.combat_ai:tick(0)
	T.eq(ALB.combat_ai:provider("ext").capabilities[1], "retreat")
end)

T.test("unregistering an unknown id is harmless", function()
	local ALB = load()
	T.falsy(ALB.combat_ai:unregister("never_existed"))
end)

--============================================================================
-- ownership defaults
--============================================================================

T.test("with no providers, Auto Loot Bots serves exactly the survival capabilities", function()
	local ALB = load()
	ALB.combat_ai:tick(0)
	T.truthy(ALB.combat_ai:serves("retreat"))
	T.truthy(ALB.combat_ai:serves("regroup"))
	T.truthy(ALB.combat_ai:serves("assist"))
	T.truthy(ALB.combat_ai:serves("escort"))
end)

T.test("with no providers, Phase-3 combat capabilities are owned by nobody", function()
	-- The honest answer: nothing implements these yet, so nobody is doing this.
	-- The core three (engage, target_selection, advanced_positioning) default to
	-- the built-in Crew Combat Brain instead -- see test_crew_brain.lua.
	local ALB = load()
	ALB.combat_ai:tick(0)
	for _, cap in ipairs({ "suppression", "flanking", "combat_planning" }) do
		T.eq(ALB.combat_ai:owner_of(cap), nil, cap .. " must be unowned")
		T.falsy(ALB.combat_ai:serves(cap), "ALB must not claim " .. cap)
	end
end)

T.test("with no providers, nothing external is active", function()
	local ALB = load()
	ALB.combat_ai:tick(0)
	T.falsy(ALB.combat_ai:external_active())
	T.eq(#ALB.combat_ai:active_providers(), 0)
	T.truthy(ALB.combat_ai:describe():find("built%-in"))
end)

--============================================================================
-- granular ownership
--============================================================================

T.test("a provider that owns engage does NOT disable survival", function()
	-- The requirement most easily lost in a refactor, and the one whose loss gets
	-- bots killed: "combat AI present, stand down" is exactly the wrong reading.
	local ALB = load()
	activate(ALB, def({ capabilities = { "engage", "target_selection" } }))
	T.eq(ALB.combat_ai:owner_of("engage"), "ext")
	T.truthy(ALB.combat_ai:serves("retreat"), "retreat must stay with Auto Loot Bots")
	T.truthy(ALB.combat_ai:serves("regroup"), "regroup must stay with Auto Loot Bots")
end)

T.test("a provider that owns retreat replaces retreat and nothing else", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat" } }))
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext")
	T.falsy(ALB.combat_ai:serves("retreat"))
	T.truthy(ALB.combat_ai:serves("regroup"), "regrouping was not claimed")
	T.truthy(ALB.combat_ai:serves("assist"))
end)

T.test("two providers can own different capabilities at once", function()
	local ALB = load()
	activate(ALB, def({ id = "fighter", capabilities = { "engage" } }))
	activate(ALB, def({ id = "mover", capabilities = { "retreat" } }))
	T.eq(ALB.combat_ai:owner_of("engage"), "fighter")
	T.eq(ALB.combat_ai:owner_of("retreat"), "mover")
	T.eq(#ALB.combat_ai:active_providers(), 2)
end)

T.test("an unclaimed capability stays with the built-in provider", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "engage", "retreat" } }))
	T.eq(ALB.combat_ai:owner_of("regroup"), BUILTIN)
	T.eq(ALB.combat_ai:owner_of("assist"), BUILTIN)
end)

T.test("priority breaks a contest between two claimants", function()
	local ALB = load()
	activate(ALB, def({ id = "low", capabilities = { "retreat" }, priority = 50 }))
	activate(ALB, def({ id = "high", capabilities = { "retreat" }, priority = 200 }))
	T.eq(ALB.combat_ai:owner_of("retreat"), "high")
end)

T.test("an external provider always outranks the built-in one", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat" }, priority = 1 }))
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext",
		"even at priority 1, an external provider beats the built-in")
end)

T.test("equal priority resolves deterministically by id", function()
	-- A map that reshuffled between scans would have bots changing brains for no
	-- reason at all.
	local ALB = load()
	activate(ALB, def({ id = "bbb", capabilities = { "retreat" }, priority = 100 }))
	activate(ALB, def({ id = "aaa", capabilities = { "retreat" }, priority = 100 }))
	local first = ALB.combat_ai:owner_of("retreat")
	for i = 1, 5 do
		-- Both keep beating: this is testing that a STEADY set resolves the same
		-- way every scan, not what happens when somebody goes quiet.
		ALB.combat_ai:heartbeat("aaa")
		ALB.combat_ai:heartbeat("bbb")
		ALB.combat_ai:tick(i)
		T.eq(ALB.combat_ai:owner_of("retreat"), first)
	end
end)

--============================================================================
-- the master switch and per-provider gating
--============================================================================

T.test("switching external combat AI off returns everything to the built-in provider", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "engage", "retreat" } }))
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext")

	ALB.settings.external_combat_ai = false
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
	T.truthy(ALB.combat_ai:serves("retreat"), "retreat must come home")
	T.eq(ALB.combat_ai:owner_of("engage"), BUILTIN, "and engage returns to the built-in brain")
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.SUSPENDED)
end)

T.test("a provider's own enabled predicate is honoured", function()
	local ALB = load()
	local on = true
	activate(ALB, def({ capabilities = { "retreat" }, enabled = function() return on end }))
	T.eq(ALB.combat_ai:owner_of("retreat"), "ext")
	on = false
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
	T.truthy(ALB.combat_ai:serves("retreat"))
end)

T.test("a capability the provider reports as unhealthy comes home alone", function()
	-- Partial failure stays partial: it keeps fighting, we take back retreating.
	local ALB = load()
	activate(ALB, def({ capabilities = { "engage", "retreat" } }))
	ALB.combat_ai:heartbeat("ext", { capabilities = { retreat = "degraded" } })
	ALB.combat_ai:tick(1)
	T.truthy(ALB.combat_ai:serves("retreat"), "the degraded capability comes back")
	T.eq(ALB.combat_ai:owner_of("engage"), "ext", "the healthy one stays")
end)

--============================================================================
-- ownership changes are announced
--============================================================================

T.test("an ownership change is announced once, with what changed", function()
	local ALB = load()
	local seen = {}
	ALB.events:subscribe(ALB.provider_contract.EVENT.OWNERSHIP_CHANGED, "test",
		function(d) seen[#seen + 1] = d end)
	activate(ALB, def({ capabilities = { "retreat" } }))
	T.truthy(#seen >= 1, "an ownership change must be announced")
	local last = seen[#seen]
	local found = false
	for _, c in ipairs(last.changes) do
		if c.capability == "retreat" and c.to == "ext" then found = true end
	end
	T.truthy(found, "the change must name the capability and the new owner")
end)

T.test("a steady state announces nothing", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat" } }))
	local seen = 0
	ALB.events:subscribe(ALB.provider_contract.EVENT.OWNERSHIP_CHANGED, "test",
		function() seen = seen + 1 end)
	for i = 1, 5 do
		ALB.combat_ai:heartbeat("ext")
		ALB.combat_ai:tick(i)
	end
	T.eq(seen, 0, "nothing changed, so nothing should be announced")
end)

T.test("the ownership map is published for diagnostics", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat" } }))
	local published = ALB.blackboard:get("capability_owners")
	T.truthy(published)
	T.eq(published.retreat, "ext")
	T.eq(published.regroup, BUILTIN)
end)

--============================================================================
-- lifecycle integration
--============================================================================

T.test("a newly registered provider is not trusted before it is stepped", function()
	local ALB = load()
	ALB.combat_ai:register_provider(def({ capabilities = { "retreat" } }))
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.UNAVAILABLE)
end)

T.test("a beating provider reaches active and owns its capabilities", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat" } }))
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.ACTIVE)
	T.truthy(ALB.combat_ai:external_active())
end)

T.test("provider state changes are announced", function()
	local ALB = load()
	local seen = {}
	ALB.events:subscribe(ALB.provider_contract.EVENT.PROVIDER_CHANGED, "test",
		function(d) seen[#seen + 1] = d end)
	activate(ALB, def({ capabilities = { "retreat" } }))
	T.truthy(#seen >= 1)
	T.eq(seen[#seen].provider, "ext")
	T.eq(seen[#seen].to, ALB.provider_lifecycle.STATE.ACTIVE)
end)

T.test("status and describe report plain values only", function()
	local ALB = load()
	activate(ALB, def({ capabilities = { "retreat", "engage" } }))
	local rows = ALB.combat_ai:status(5)
	T.eq(#rows, 1)
	T.eq(type(rows[1].id), "string")
	T.eq(type(rows[1].state), "string")
	T.truthy(rows[1].owns:find("retreat", 1, true))
	T.truthy(ALB.combat_ai:describe():find("ext", 1, true))
end)

T.test("a heartbeat from an unknown provider is ignored", function()
	-- Otherwise a stale timer in an unloaded mod keeps a phantom provider alive.
	local ALB = load()
	T.falsy(ALB.combat_ai:heartbeat("ghost"))
	T.eq(ALB.provider_health:beats("ghost"), 0)
end)

T.test("the registry does nothing at all with no providers registered", function()
	-- The stock install. The tick must be a cheap no-op, not a scan over nothing.
	local ALB = load()
	for i = 1, 10 do ALB.combat_ai:tick(i) end
	T.eq(ALB.combat_ai:count(), 0)
	T.falsy(ALB.combat_ai:external_active())
end)
