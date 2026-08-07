-- Auto Loot Bots :: the behaviour context is equivalent with and without the
-- world model (v5)
--
-- V5.0 rewired the behaviour manager to read the world model's fused snapshot
-- instead of querying the group AI for itself, keeping the v4 gathering as a
-- fallback. Every existing behaviour's utility function reads that context, so if
-- the two paths ever disagree the tactical roles change meaning depending on
-- whether an unrelated setting is on. These tests hold the two paths to the same
-- answer on identical inputs -- the regression guard for the refactor.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("nav.lua")
	mock.load("priorities.lua")
	mock.load("perception/world_model.lua")
	mock.load("managers/behavior.lua")
	return _G.AutoLootBots
end

-- The legacy path calls bags.find_loose() directly, which reaches for the global
-- World; the world-model path reaches it through a guard. Both need the stub here.
local function no_loot()
	_G.World = { find_units_quick = function() return {} end }
end

local function unit(opts)
	opts = opts or {}
	local u = { _alive = true }
	u.brain = function() return { is_available_for_assignment = function() return true end } end
	u.position = function() return _G.Vector3(0, 0, 0) end
	u.movement = function() return { downed = function() return opts.downed == true end } end
	u.character_damage = function() return { need_revive = function() return opts.downed == true end } end
	return u
end

-- Populate the engine with a crew and a mode. `whisper=false` means loud.
local function world(opts)
	local p, b2, d = unit(), unit(), unit({ downed = true })
	local gs = {
		whisper_mode = function() return opts.whisper end,
		all_char_criminals = function() return { { unit = p }, { unit = b2 }, { unit = d } } end,
		all_player_criminals = function() return { { unit = p } } end,
		all_AI_criminals = function() return { { unit = b2 } } end,
	}
	_G.managers = { groupai = { state = function() return gs end } }
	no_loot()
	return p, b2, d
end

-- The fields every behaviour's utility/can_run actually reads.
local function shape(ctx)
	return {
		now = ctx.now,
		loud = ctx.loud,
		allies = #ctx.allies,
		players = #ctx.players,
		downed = #ctx.downed,
		has_loot_work = ctx.has_loot_work,
		stuck = #ctx.stuck_positions,
	}
end

local function assert_same(a, b, label)
	for k, v in pairs(a) do
		T.eq(v, b[k], (label or "ctx") .. " field '" .. k .. "' differs")
	end
end

T.test("world-model and legacy contexts agree in a loud heist", function()
	local ALB = load()
	world({ whisper = false })
	ALB.world_model:tick(9)
	local from_world = shape(ALB.behavior:_build_ctx_from_world(9, ALB.world_model:snapshot()))
	local legacy = shape(ALB.behavior:_build_ctx_legacy(9))
	assert_same(from_world, legacy, "loud")
	T.eq(from_world.loud, true)
end)

T.test("world-model and legacy contexts agree in stealth", function()
	local ALB = load()
	world({ whisper = true })
	ALB.world_model:tick(3)
	local from_world = shape(ALB.behavior:_build_ctx_from_world(3, ALB.world_model:snapshot()))
	local legacy = shape(ALB.behavior:_build_ctx_legacy(3))
	assert_same(from_world, legacy, "stealth")
	T.eq(from_world.loud, false)
end)

T.test("world-model and legacy contexts agree on the crew and the downed", function()
	local ALB = load()
	world({ whisper = false })
	ALB.world_model:tick(1)
	local from_world = shape(ALB.behavior:_build_ctx_from_world(1, ALB.world_model:snapshot()))
	local legacy = shape(ALB.behavior:_build_ctx_legacy(1))
	T.eq(from_world.allies, 3)
	T.eq(from_world.players, 1)
	T.eq(from_world.downed, 1)
	assert_same(from_world, legacy, "crew")
end)

T.test("_build_ctx takes the world-model path once a snapshot exists", function()
	local ALB = load()
	world({ whisper = false })
	ALB.world_model:tick(2)
	local ctx = ALB.behavior:_build_ctx(2)
	T.truthy(ctx.world, "the snapshot must be threaded through for v5 consumers")
	T.eq(ctx.world, ALB.world_model:snapshot())
	T.eq(ctx.loud, true)
end)

T.test("_build_ctx falls back to legacy gathering when the world model is off", function()
	local ALB = load()
	world({ whisper = false })
	ALB.settings.world_model = false
	ALB.world_model:tick(2)                     -- disabled: publishes nothing
	local ctx = ALB.behavior:_build_ctx(2)
	T.falsy(ctx.world, "the fallback path must not fabricate a snapshot")
	T.eq(ctx.loud, true)                        -- ...but must still read the mode
	T.eq(#ctx.allies, 3)
	T.eq(#ctx.downed, 1)
end)

T.test("_build_ctx falls back before the world model has ever ticked", function()
	-- The empty snapshot reports mode "idle"; treating it as real would tell every
	-- behaviour the map was abandoned.
	local ALB = load()
	world({ whisper = false })
	local ctx = ALB.behavior:_build_ctx(0)
	T.falsy(ctx.world)
	T.eq(#ctx.allies, 3)
end)

T.test("stuck positions are read the same way on both paths", function()
	local ALB = load()
	world({ whisper = false })
	ALB.navigation = {
		recent_stuck_positions = function() return { _G.Vector3(1, 2, 3) } end,
	}
	ALB.world_model:tick(5)
	T.eq(#ALB.behavior:_build_ctx(5).stuck_positions, 1)
	ALB.settings.world_model = false
	ALB.world_model:tick(6)
	T.eq(#ALB.behavior:_build_ctx(6).stuck_positions, 1)
end)

T.test("the coordinator context threads the snapshot through and keeps loud", function()
	local ALB = load()
	mock.load("core/capabilities.lua")
	mock.load("net/sync.lua")
	mock.load("tasks/task.lua")
	mock.load("planning/assignment_solver.lua")
	mock.load("managers/coordinator.lua")
	world({ whisper = false })
	ALB.world_model:tick(4)
	local ctx = ALB.coordinator:_build_ctx(4)
	T.eq(ctx.t, 4)
	T.eq(ctx.loud, true)
	T.eq(ctx.world, ALB.world_model:snapshot())

	ALB.settings.world_model = false
	ALB.world_model:tick(5)
	local fallback = ALB.coordinator:_build_ctx(5)
	T.falsy(fallback.world)
	T.eq(fallback.loud, true, "the v4 derivation must still see the mode")
end)
