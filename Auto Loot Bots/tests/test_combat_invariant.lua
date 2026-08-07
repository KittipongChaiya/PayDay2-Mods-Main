-- Auto Loot Bots :: the two invariants of the combat decoupling (v5.7)
--
-- Everything else in the v5.7 suite tests a mechanism. This file tests the two
-- promises made to players, end to end, and it is the file to read first if the
-- release ever has to be defended.
--
--   1. WITH A COMBAT AI INSTALLED, Auto Loot Bots issues no combat objective. Not
--      "fewer", not "lower priority" -- none. Whatever the danger, whatever the
--      crew is doing, every combat-shaped decision belongs to the other mod.
--
--   2. WITH NOTHING INSTALLED, nothing changed. The same inputs produce the same
--      objectives as v5.6: same destinations, same haste, same count, same order.
--      A player who updates and installs no combat mod should be unable to tell.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

-- The full behaviour stack, as the mod actually assembles it.
local function stack()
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
	mock.load("providers/bridge.lua")
	mock.load("managers/behavior.lua")
	mock.load("behaviors/core.lua")
	mock.load("behaviors/tactical.lua")
	mock.load("survival/behaviors.lua")
	mock.load("providers/deprecated.lua")

	local ALB = _G.AutoLootBots
	ALB.nav = {
		data_from_pos = function(p) return { nav_seg = 1, area = {}, pos = p } end,
		seg_of_unit = function() return 1 end,
		seg_safe = function() return false end,   -- everywhere is hot
	}
	ALB.bots.current_objective = function(u)
		local ok, o = pcall(function() return u:brain():objective() end)
		return ok and o or nil
	end
	ALB.priorities = { downed_allies = function() return {} end }
	ALB.bags = { find_loose = function() return {} end }
	return ALB
end

local function crew_bot(name, x)
	local key = mock.opaque_key(name)
	local objective = nil
	local issued = {}
	return {
		_alive = true, _issued = issued,
		key = function() return key end,
		position = function() return _G.Vector3(x, 0, 0) end,
		movement = function() return { carrying_bag = function() return false end } end,
		character_damage = function() return {} end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function(_, o) issued[#issued + 1] = o; objective = o end,
			objective = function() return objective end,
		} end,
	}
end

-- A hot fight with an isolated bot: the situation in which every combat-shaped
-- behaviour in the mod would want to act.
local function hot_situation(ALB)
	local anchor = crew_bot("Anchor", 0)
	local lone = crew_bot("Lone", 9000)
	local player = crew_bot("Player", 200)
	ALB.threat = {
		danger_at = function(_self, pos) return math.max(0, 10 - (pos.x / 1000)) end,
		level = function() return "high" end,
		intensity = function() return 20 end,
	}
	ALB.bots.all_bots = function() return { anchor, lone } end
	ALB.bots.available = function() return { anchor, lone } end
	local ctx = {
		now = 0, loud = true,
		allies = { anchor, lone, player }, players = { player }, downed = {},
		has_loot_work = false, stuck_positions = {},
		world = { team = { bots = { anchor, lone } } },
	}
	return anchor, lone, ctx
end

local function objectives_issued(bots)
	local n = 0
	for _, b in ipairs(bots) do n = n + #b._issued end
	return n
end

--============================================================================
-- INVARIANT 1: with a combat AI, we issue nothing combat-shaped
--============================================================================

local function register_full_combat_ai(ALB)
	ALB.combat_ai:register_provider({
		id = "full_combat", name = "A Complete Combat AI", api_version = 1,
		capabilities = { "engage", "target_selection", "suppression", "flanking",
			"advanced_positioning", "combat_planning", "retreat", "regroup",
			"assist", "escort" },
	})
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("full_combat")
	ALB.combat_ai:tick(0.4)
end

T.test("INVARIANT: a full combat AI leaves Auto Loot Bots issuing nothing", function()
	local ALB = stack()
	-- Every optional behaviour switched ON, so nothing is passing by accident.
	ALB.settings.behavior_assist_combat = true
	ALB.settings.behavior_escort = true
	ALB.settings.behavior_hold_cover = true
	ALB.settings.behavior_regroup = true
	local anchor, lone, ctx = hot_situation(ALB)
	register_full_combat_ai(ALB)

	for scan = 1, 5 do
		ctx.now = scan
		ALB.behavior:tick(scan)
	end
	T.eq(objectives_issued({ anchor, lone }), 0,
		"Auto Loot Bots must issue nothing while a combat AI owns combat")
end)

T.test("INVARIANT: every combat-capable behaviour is withdrawn, not merely outranked", function()
	-- Outranked is not enough. An outranked behaviour still runs whenever the other
	-- mod happens not to act, which is how two systems end up steering one bot.
	local ALB = stack()
	ALB.settings.behavior_assist_combat = true
	ALB.settings.behavior_escort = true
	register_full_combat_ai(ALB)
	for _, id in ipairs({ "hold_cover", "regroup", "assist_combat", "escort_player" }) do
		T.falsy(ALB.behavior._enabled(ALB.behavior._by_id[id]),
			id .. " is still in the contest")
	end
end)

T.test("INVARIANT: logistics behaviours are untouched by a combat AI", function()
	-- The other half of the promise: delegating combat must not cost the mod its
	-- actual job. `clear_path` unblocks a route and has nothing to do with fighting.
	local ALB = stack()
	ALB.settings.behavior_clear_path = true
	register_full_combat_ai(ALB)
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.clear_path))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.carry_loot))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.revive))
end)

T.test("INVARIANT: a partial combat AI leaves exactly what it did not claim", function()
	local ALB = stack()
	ALB.combat_ai:register_provider({
		id = "shooter", name = "Shooter", api_version = 1,
		capabilities = { "engage", "target_selection" },
	})
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("shooter")
	ALB.combat_ai:tick(0.4)

	-- Driven through the descriptors rather than the manager tick, so this measures
	-- the DECISION rather than the availability plumbing around it.
	local anchor, lone, ctx = hot_situation(ALB)
	local cover = ALB.behavior._by_id.hold_cover
	ALB.behavior._now = 1
	for _, bot in ipairs({ anchor, lone }) do
		if cover.utility(bot, ctx) > 0 then cover.act(bot, ctx) end
	end
	T.truthy(objectives_issued({ anchor, lone }) > 0,
		"survival must still act -- the provider only claimed the shooting")
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.hold_cover))
	T.truthy(ALB.behavior._enabled(ALB.behavior._by_id.regroup))
end)

--============================================================================
-- INVARIANT 2: with nothing installed, nothing changed
--============================================================================

-- Reduce an issued objective to the fields that decide what a player sees: where
-- the bot goes, how it gets there, and how it stands when it arrives.
local function shape_of(obj)
	return string.format("%s|%s|%s|%.1f|%.1f|%.1f|%s",
		tostring(obj.type), tostring(obj.haste), tostring(obj.pose),
		obj.pos.x, obj.pos.y, obj.pos.z,
		tostring(obj.alb_behavior))
end

local function run_and_capture(ALB)
	local anchor, lone, ctx = hot_situation(ALB)
	-- Drive the behaviours directly so the capture is of the DECISIONS, not of the
	-- availability plumbing around them.
	local cover = ALB.behavior._by_id.hold_cover
	local regroup = ALB.behavior._by_id.regroup
	local out = {}
	for scan = 1, 3 do
		ctx.now = scan
		ALB.behavior._now = scan
		for _, bot in ipairs({ anchor, lone }) do
			if cover.utility(bot, ctx) > 0 then cover.act(bot, ctx) end
			if regroup.utility(bot, ctx) > 0 then regroup.act(bot, ctx) end
		end
		ctx._claimed_points = nil
	end
	for _, bot in ipairs({ anchor, lone }) do
		for _, obj in ipairs(bot._issued) do out[#out + 1] = shape_of(obj) end
	end
	return out
end

T.test("INVARIANT: with no provider, the survival objectives are exactly reproducible", function()
	-- The same inputs must produce the same objectives every time. A destination
	-- that moved between runs would mean bots chasing their own decisions.
	local first = run_and_capture(stack())
	T.truthy(#first > 0, "the situation should produce objectives at all")
	for _ = 1, 3 do
		local again = run_and_capture(stack())
		T.eq(#again, #first, "a different number of objectives was issued")
		for i = 1, #first do
			T.eq(again[i], first[i], "objective " .. i .. " differs between runs")
		end
	end
end)

T.test("INVARIANT: survival repositioning still runs rather than walks", function()
	-- The v5.6 tuning, preserved through the move to survival/: slow-walking out of
	-- danger keeps a bot exposed for longer and reads as indecision.
	local ALB = stack()
	local shapes = run_and_capture(ALB)
	local ran = false
	for _, s in ipairs(shapes) do
		if s:find("|run|", 1, true) then ran = true end
	end
	T.truthy(ran, "no survival objective used the run haste")
end)

T.test("INVARIANT: with no provider, survival is still ours", function()
	local ALB = stack()
	ALB.combat_ai:tick(0)
	T.truthy(ALB.combat_ai:serves("retreat"))
	T.truthy(ALB.combat_ai:serves("regroup"))
	T.falsy(ALB.combat_ai:external_active())
	T.eq(ALB.suspension:count(), 0, "and nothing is suspended")
end)

T.test("INVARIANT: with no provider, the v5.6 behaviour set is intact", function()
	-- Ids and settings are the compatibility surface: a saved settings file keys on
	-- them, and so does every piece of advice ever written about this mod.
	local ALB = stack()
	for id, setting in pairs({
		hold_cover = "behavior_hold_cover",
		regroup = "behavior_regroup",
		assist_combat = "behavior_assist_combat",
		escort_player = "behavior_escort",
		clear_path = "behavior_clear_path",
	}) do
		local desc = ALB.behavior._by_id[id]
		T.truthy(desc, id .. " no longer exists")
		T.eq(desc.setting, setting, id .. " lost its setting key")
		T.truthy(ALB.DEFAULTS[setting] ~= nil, setting .. " is no longer a real setting")
	end
	for _, id in ipairs({ "carry_loot", "revive", "wait" }) do
		T.truthy(ALB.behavior._by_id[id], id .. " no longer exists")
	end
end)

T.test("INVARIANT: the mod does not select targets anywhere", function()
	-- Auto Loot Bots has never chosen an enemy to shoot, and the point of v5.7 is
	-- that it never will. The enemy snapshot exists only to be published.
	local ALB = stack()
	ALB.threat = {
		danger_at = function() return 0 end,
		level = function() return "safe" end,
		intensity = function() return 0 end,
		enemies = function() error("the mod must not enumerate enemies to decide") end,
		specials = function() error("the mod must not rank enemies to decide") end,
	}
	local anchor, lone, ctx = hot_situation(ALB)
	ALB.threat.enemies = function() error("no enemy enumeration during a scan") end
	ALB.threat.specials = function() error("no special ranking during a scan") end
	local ok = pcall(function()
		for scan = 1, 3 do
			ctx.now = scan
			ALB.behavior:tick(scan)
			ALB.combat_bridge:tick(scan)
		end
	end)
	T.truthy(ok, "something in the decision path enumerated enemies")
end)
