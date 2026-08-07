-- Auto Loot Bots :: unit tests for the world model (v5 perception)
--
-- The world model is the one place v5 reads the mission from, so two properties
-- matter more than any individual field: `build` must be pure (same raw input,
-- same snapshot) and `_gather` must NEVER propagate an engine failure -- a broken
-- accessor has to degrade to an empty snapshot, not take the scan down with it.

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
	-- v5.7: the snapshot reads the level and intensity through the danger authority.
	mock.load("intel/danger.lua")
	mock.load("perception/world_model.lua")
	return _G.AutoLootBots
end

local function unit(opts)
	opts = opts or {}
	local u = { _alive = opts.alive ~= false }
	u.brain = function() return { is_available_for_assignment = function() return true end } end
	u.position = function() return _G.Vector3(opts.x or 0, opts.y or 0, 0) end
	u.movement = function() return { downed = function() return opts.downed == true end } end
	u.character_damage = function() return { need_revive = function() return opts.downed == true end } end
	return u
end

-- A group-AI stand-in. `whisper` nil means the accessor is absent entirely,
-- which is a different case from whisper_mode() returning false.
local function groupai(opts)
	opts = opts or {}
	local gs = {
		all_char_criminals = function() return opts.criminals or {} end,
		all_player_criminals = function() return opts.players or {} end,
		all_AI_criminals = function() return opts.bots or {} end,
	}
	if opts.whisper ~= nil then
		gs.whisper_mode = function() return opts.whisper end
	end
	return { groupai = { state = function() return gs end } }
end

--== pure: derive_loud =======================================================

T.test("derive_loud reports not-loud when there is no group AI state", function()
	local ALB = load()
	T.falsy(ALB.world_model.derive_loud({ in_heist = false }))
end)

T.test("derive_loud inverts whisper mode when the accessor exists", function()
	local ALB = load()
	local WM = ALB.world_model
	T.falsy(WM.derive_loud({ in_heist = true, whisper = true }), "whisper on = stealth")
	T.truthy(WM.derive_loud({ in_heist = true, whisper = false }), "whisper off = loud")
end)

T.test("derive_loud treats a group AI state with no whisper accessor as loud", function()
	-- Matches ALB:is_enabled_for_mode: in a heist with no way to ask about
	-- whisper mode, the mod behaves as though the alarm has gone off.
	local ALB = load()
	T.truthy(ALB.world_model.derive_loud({ in_heist = true, whisper = nil }))
end)

--== pure: build =============================================================

T.test("build fills every section from raw inputs", function()
	local ALB = load()
	local a, b = unit(), unit()
	local snap = ALB.world_model.build({
		t = 12.5,
		in_heist = true,
		whisper = false,
		allies = { a, b }, players = { a }, bots = { b },
		downed = { a }, available = { b }, carrying = { b },
		loose = 3,
		threat_level = "medium", threat_intensity = 9,
		escape = { available = true, kinds = { van = true } },
		nav_ready = true,
		dests = 2,
	})
	T.eq(snap.t, 12.5)
	T.eq(snap.loud, true)
	T.eq(snap.mode, "loud")
	T.eq(snap.in_heist, true)
	T.eq(snap.threat.level, "medium")
	T.eq(snap.threat.intensity, 9)
	T.eq(#snap.team.allies, 2)
	T.eq(#snap.team.players, 1)
	T.eq(#snap.team.bots, 1)
	T.eq(#snap.team.downed, 1)
	T.eq(#snap.team.available, 1)
	T.eq(#snap.team.carrying, 1)
	T.eq(snap.team.bot_count, 1)
	T.eq(snap.loot.loose, 3)
	T.eq(snap.loot.has_work, true)
	T.eq(snap.escape.available, true)
	T.eq(snap.nav_ready, true)
	T.eq(snap.dests, 2)
end)

T.test("build tolerates a completely empty raw table", function()
	local ALB = load()
	local snap = ALB.world_model.build({})
	T.eq(snap.t, 0)
	T.eq(snap.loud, false)
	T.eq(snap.mode, "idle")
	T.eq(snap.threat.level, "safe")
	T.eq(snap.threat.intensity, 0)
	T.eq(#snap.team.allies, 0)
	T.eq(snap.loot.loose, 0)
	T.eq(snap.loot.has_work, false)
	T.eq(snap.escape.available, false)
	T.eq(snap.nav_ready, false)
end)

T.test("build is pure -- the same raw input yields an equal snapshot every time", function()
	local ALB = load()
	local raw = { t = 1, in_heist = true, whisper = true, loose = 2, threat_intensity = 4 }
	local one = ALB.world_model.build(raw)
	local two = ALB.world_model.build(raw)
	T.eq(one.t, two.t)
	T.eq(one.mode, two.mode)
	T.eq(one.loot.loose, two.loot.loose)
	T.eq(one.threat.intensity, two.threat.intensity)
	T.falsy(one == two, "each build must return a fresh table, not a shared one")
end)

T.test("mode names the stealth and loud cases distinctly", function()
	local ALB = load()
	T.eq(ALB.world_model.build({ in_heist = true, whisper = true }).mode, "stealth")
	T.eq(ALB.world_model.build({ in_heist = true, whisper = false }).mode, "loud")
	T.eq(ALB.world_model.build({ in_heist = false }).mode, "idle")
end)

--== gather: must fail safe ==================================================

T.test("gather returns an empty-but-valid snapshot with no engine at all", function()
	local ALB = load()
	_G.managers = {}
	local snap = ALB.world_model.build(ALB.world_model:_gather(5))
	T.eq(snap.t, 5)
	T.eq(snap.in_heist, false)
	T.eq(snap.mode, "idle")
	T.eq(#snap.team.allies, 0)
end)

T.test("gather survives accessors that throw", function()
	local ALB = load()
	_G.managers = {
		groupai = { state = function() error("boom") end },
		enemy = { all_enemies = function() error("boom") end },
	}
	local ok, snap = pcall(function() return ALB.world_model.build(ALB.world_model:_gather(1)) end)
	T.truthy(ok, "a throwing accessor must not escape gather")
	T.eq(snap.in_heist, false)
	T.eq(snap.threat.level, "safe")
end)

T.test("gather reads the live rosters when the group AI is present", function()
	local ALB = load()
	local p, b, d = unit(), unit(), unit({ downed = true })
	_G.managers = groupai({
		whisper = false,
		criminals = { { unit = p }, { unit = b }, { unit = d } },
		players = { { unit = p } },
		bots = { { unit = b } },
	})
	local snap = ALB.world_model.build(ALB.world_model:_gather(2))
	T.eq(snap.in_heist, true)
	T.eq(snap.loud, true)
	T.eq(#snap.team.allies, 3)
	T.eq(#snap.team.players, 1)
	T.eq(#snap.team.bots, 1)
	T.eq(#snap.team.downed, 1)
end)

T.test("gather reads threat level and escape state from their managers", function()
	local ALB = load()
	ALB.threat = { level = function() return "high" end, intensity = function() return 21 end }
	ALB.mission_analysis = {
		escape_state = function() return { available = true, kinds = { boat = true } } end,
		current = function() return { {}, {} } end,
	}
	local snap = ALB.world_model.build(ALB.world_model:_gather(3))
	T.eq(snap.threat.level, "high")
	T.eq(snap.threat.intensity, 21)
	T.eq(snap.escape.available, true)
	T.eq(snap.escape.kinds.boat, true)
	T.eq(snap.dests, 2)
end)

--== manager lifecycle =======================================================

T.test("tick publishes the snapshot to the blackboard and the accessor", function()
	local ALB = load()
	_G.managers = groupai({ whisper = false })
	ALB.world_model:tick(4)
	local snap = ALB.world_model:snapshot()
	T.eq(snap.t, 4)
	T.eq(snap.loud, true)
	T.eq(ALB.blackboard:get("world"), snap, "the blackboard fact must be the same snapshot")
end)

T.test("snapshot before the first tick is a valid empty snapshot, not nil", function()
	local ALB = load()
	local snap = ALB.world_model:snapshot()
	T.truthy(snap, "consumers must never have to nil-check the snapshot")
	T.eq(snap.mode, "idle")
	T.eq(#snap.team.allies, 0)
end)

T.test("a disabled world model stops publishing and clears the fact", function()
	local ALB = load()
	_G.managers = groupai({ whisper = false })
	ALB.world_model:tick(1)
	T.truthy(ALB.blackboard:get("world"))
	ALB.settings.world_model = false
	ALB.world_model:tick(2)
	T.falsy(ALB.blackboard:get("world"), "a disabled layer must not leave stale data")
	T.eq(ALB.world_model:snapshot().mode, "idle")
end)

T.test("on_stop clears the snapshot so nothing leaks between heists", function()
	local ALB = load()
	_G.managers = groupai({ whisper = false })
	ALB.world_model:tick(1)
	ALB.world_model:on_stop()
	T.eq(ALB.world_model:snapshot().mode, "idle")
	T.falsy(ALB.blackboard:get("world"))
end)

T.test("the world model registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "world_model" then found = true end
	end
	T.truthy(found, "world_model must be driven by the registry")
end)
