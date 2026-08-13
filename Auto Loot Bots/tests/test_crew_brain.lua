-- Auto Loot Bots :: Crew Combat Brain unit tests (v5.8)
--
-- The brain is the built-in DEFAULT, never a competitor: with no external
-- provider the core combat capabilities belong to alb_builtin, and the moment a
-- healthy external claims one it wins -- the same yield the survival
-- capabilities have honoured since v5.7. These tests pin both directions of
-- that handover, because a brain that failed to yield would break every
-- third-party combat mod the provider API exists for.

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

-- Register a healthy external provider and tick it to READY, mirroring the
-- activation recipe in test_provider_failure.lua.
local function activate_external(ALB, caps)
	ALB.combat_ai:register_provider({
		id = "ext", name = "External AI", api_version = 1,
		capabilities = caps,
	})
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
end

T.test("stock install: the built-in brain owns the core combat capabilities", function()
	local ALB = load()
	local CT = ALB.provider_contract
	ALB.combat_ai:tick(0)
	for _, cap in ipairs({ "engage", "target_selection", "advanced_positioning" }) do
		T.eq(ALB.combat_ai:owner_of(cap), CT.BUILTIN_ID,
			cap .. " must default to the built-in brain")
		T.truthy(ALB.combat_ai:serves(cap), cap .. " must be served in a stock install")
	end
end)

T.test("phase-3 capabilities stay unserved until they exist", function()
	local ALB = load()
	ALB.combat_ai:tick(0)
	for _, cap in ipairs({ "suppression", "flanking", "combat_planning" }) do
		T.eq(ALB.combat_ai:owner_of(cap), nil,
			cap .. " must stay unserved -- nothing implements it yet")
	end
end)

T.test("an external provider takes target_selection and the brain yields", function()
	local ALB = load()
	local CT = ALB.provider_contract
	activate_external(ALB, { "target_selection" })
	T.eq(ALB.combat_ai:owner_of("target_selection"), "ext")
	T.falsy(ALB.combat_ai:serves("target_selection"))
	-- Granularity: engage was not claimed, so the brain keeps it.
	T.eq(ALB.combat_ai:owner_of("engage"), CT.BUILTIN_ID)
end)

T.test("the brain takes target_selection back when the external is gone", function()
	local ALB = load()
	local CT = ALB.provider_contract
	activate_external(ALB, { "target_selection", "engage" })
	ALB.combat_ai:unregister("ext", "test teardown")
	T.eq(ALB.combat_ai:owner_of("target_selection"), CT.BUILTIN_ID)
	T.eq(ALB.combat_ai:owner_of("engage"), CT.BUILTIN_ID)
end)
