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
	mock.load("intel/danger.lua")
	mock.load("combat_ai/targeting.lua")
	mock.load("combat_ai/brain.lua")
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

-- A stand-in threat manager, shaped like the one test_danger.lua uses.
local function fake_enemies(ALB, rows)
	ALB.threat = {
		danger_at = function() return 0 end,
		level = function() return "high" end,
		intensity = function() return 3 end,
		enemies = function() return rows end,
		specials = function() return {} end,
	}
end

local function enemy(name, etype, x)
	local u_key = mock.opaque_key(name)
	return { key = name, type = etype, pos = _G.Vector3(x, 0, 0),
		unit = { key = function() return u_key end } }
end

T.test("the brain elects the special as crew focus", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500), enemy("cloaker", "spooc", 1500) })
	ALB.combat_brain:tick(1)
	local f = ALB.combat_brain:focus()
	T.truthy(f, "a focus must be elected while targeting is active")
	T.eq(f.key, "cloaker")
	T.truthy(ALB.combat_brain:focus_u_key() ~= nil, "the hook needs the raw key")
end)

T.test("focus is a fresh copy each call and carries no unit or raw key", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(1)
	local a, b = ALB.combat_brain:focus(), ALB.combat_brain:focus()
	T.truthy(a ~= b, "each caller must get its own table")
	T.eq(a.unit, nil); T.eq(a.u_key, nil)
	a.key = "corrupted"
	T.eq(ALB.combat_brain:focus().key, "cop", "mutating a copy must change nothing")
end)

T.test("no focus without targeting: master off, feature off, or capability lost", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })

	ALB.settings.combat_brain_enabled = false
	ALB.combat_brain:tick(1)
	T.eq(ALB.combat_brain:focus(), nil, "master switch must gate the brain")

	ALB.settings.combat_brain_enabled = true
	ALB.settings.targeting_focus_fire = false
	ALB.combat_brain:tick(2)
	T.eq(ALB.combat_brain:focus(), nil, "the feature toggle must gate targeting")

	ALB.settings.targeting_focus_fire = true
	activate_external(ALB, { "target_selection" })
	ALB.combat_brain:tick(3)
	T.eq(ALB.combat_brain:focus(), nil,
		"an external owner of target_selection must silence the brain")
end)

T.test("focus clears when the enemy list empties, and on heist boundaries", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(1)
	T.truthy(ALB.combat_brain:focus())
	fake_enemies(ALB, {})
	ALB.combat_brain:tick(2)
	T.eq(ALB.combat_brain:focus(), nil, "a dead crowd leaves nothing to focus")
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(3)
	ALB.combat_brain:on_stop()
	T.eq(ALB.combat_brain:focus(), nil, "no focus may survive the heist")
end)
