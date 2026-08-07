-- Auto Loot Bots :: engine keys are never ordered (v5 cross-module guard)
--
-- `unit:key()` returns userdata in-engine. Userdata has no `<` operator, so
-- `table.sort` over raw keys raises -- and because manager ticks are pcall-
-- guarded, the manager then silently does nothing on every scan while filling
-- the log with the same warning. That is a uniquely nasty failure: the mod looks
-- alive, the tests are green, and one subsystem is simply dead.
--
-- It has shipped once already. Every v5 module that needs a stable order works
-- on a `tostring()` projection and keeps the raw key only as an identity; this
-- file drives each of them with keys that reject comparison, so a regression
-- fails here rather than in someone's heist.
--
-- A per-module test would not be enough on its own: the failure appears when a
-- module is fed REAL keys, and each module's own tests are free to use
-- convenient strings. This file exists to feed them all the awkward type.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function base()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	return _G.AutoLootBots
end

-- A unit whose key() is opaque, as it is in-engine.
local function unit(name, x)
	local key = mock.opaque_key(name)
	return {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(x or 0, 0, 0) end,
		movement = function() return { downed = function() return false end } end,
		character_damage = function() return { need_revive = function() return false end } end,
	}
end

local function snapshot_of(units)
	return { in_heist = true, t = 0, loud = true,
		threat = { level = "safe", intensity = 0 },
		team = { allies = units, players = units, bots = units, downed = {},
			available = units, carrying = {}, bot_count = #units, downed_count = 0 },
		loot = { loose = 3, has_work = true },
		escape = { available = false, kinds = {} }, nav_ready = true, dests = 1 }
end

T.test("the arbiter partitions a crew of opaque-keyed bots without ordering them", function()
	local ALB = base()
	mock.load("planning/assignment_solver.lua")
	mock.load("tasks/task.lua")
	mock.load("planning/arbiter.lua")
	ALB.settings.goal_arbitration = true

	local units = {}
	for i = 1, 6 do units[i] = unit("bot" .. i) end
	ALB.world_model = { snapshot = function() return snapshot_of(units) end }
	ALB.mission_plan = { state = function()
		return { loose = 3, dests = 1, escape_available = false, downed = 0,
			bots = 6, threat = "safe", loud = true, drills_pending = 0 }
	end }
	ALB.bots = { available = function() return units end }

	local ok, err = pcall(function() ALB.arbiter:tick(0) end)
	T.truthy(ok, "arbiter ordered raw engine keys: " .. tostring(err))
	T.truthy(#ALB.arbiter:pool_for("loot") > 0, "and it actually allocated a pool")
end)

T.test("intent prediction handles opaque-keyed players", function()
	local ALB = base()
	mock.load("sensors.lua")
	mock.load("intel/intent.lua")

	local units = {}
	for i = 1, 4 do units[i] = unit("player" .. i, i * 100) end
	local downed = { unit("casualty", 50) }
	ALB.world_model = { snapshot = function()
		local snap = snapshot_of(units)
		snap.team.downed = downed
		return snap
	end }

	local ok, err = pcall(function() ALB.intent:tick(0) end)
	T.truthy(ok, "intent ordered raw engine keys: " .. tostring(err))
	local pred = ALB.blackboard:get("predicted_intent")
	local n = 0
	for _ in pairs(pred) do n = n + 1 end
	T.eq(n, 4, "every player must still get a prediction")
end)

T.test("the influence map orders only its own string cell keys", function()
	local ALB = base()
	mock.load("intel/influence.lua")
	-- Enemy records carry a `key` that is opaque, exactly as threat:enemies()
	-- resolves it from a unit.
	local enemies = {}
	for i = 1, 40 do
		enemies[i] = { pos = { x = i * 700, y = 0, z = 0 }, type = "cop",
			key = mock.opaque_key("enemy" .. i) }
	end
	ALB.threat = {
		enemies = function() return enemies end,
		special_weight = function() return 1 end,
	}
	ALB.C.influence_max_cells = 8   -- force the bounding sort to run

	local ok, err = pcall(function() ALB.influence:tick(0) end)
	T.truthy(ok, "influence ordered raw engine keys: " .. tostring(err))
	local h = ALB.influence:size()
	T.truthy(h <= 8 and h > 0, "the field was bounded, so the sort really ran (" .. h .. ")")
end)

T.test("teamwork assigns roles across a crew of opaque-keyed bots", function()
	local ALB = base()
	mock.load("planning/htn.lua")
	mock.load("managers/teamwork.lua")

	local units = {}
	for i = 1, 5 do units[i] = unit("bot" .. i) end
	ALB.world_model = { snapshot = function() return snapshot_of(units) end }
	ALB.mission_plan = { steps = function()
		return { { task = "revive" }, { task = "fix_drill" }, { task = "collect_loot" } }
	end }

	local ok, err = pcall(function() ALB.teamwork:tick(0) end)
	T.truthy(ok, "teamwork ordered raw engine keys: " .. tostring(err))
	for _, u in ipairs(units) do
		T.truthy(ALB.teamwork:role_of(u:key()), "every bot must have a role")
	end
end)

T.test("the blackboard stores and reaps opaque-keyed owners", function()
	local ALB = base()
	local a, b = mock.opaque_key("botA"), mock.opaque_key("ghost")
	ALB.blackboard:claim("r1", a, { since = 0 })
	ALB.blackboard:claim("r2", b, { since = 0 })
	local ok, err = pcall(function()
		local stale = ALB.blackboard:stale_claims(100, 5)
		local orphans = ALB.blackboard:orphan_claims({ [a] = true })
		return #stale + #orphans
	end)
	T.truthy(ok, "blackboard ordered raw engine keys: " .. tostring(err))
end)
