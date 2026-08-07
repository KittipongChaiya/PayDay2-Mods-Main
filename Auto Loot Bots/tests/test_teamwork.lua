-- Auto Loot Bots :: unit tests for the teamwork layer (v5)
--
-- Two things live here. Roles and overload are PUBLISHED -- read-only signals
-- whose consumers arrive in later phases and in the diagnostics dump. Orphaned
-- claim reaping is the one thing that acts, and it acts only correctively:
-- releasing a resource held by a bot that no longer exists.
--
-- The reaping tests are mostly about REFUSING to act. Releasing every claim at
-- once because the roster momentarily could not be read would be far worse than
-- leaking one, so the module declines to answer whenever it is unsure -- and a
-- confirmed orphan must survive several scans before anything is released.
--
-- This module is also where a shipped crash came from once: sorting raw
-- `unit:key()` values, which are userdata in-engine with no `<` operator. The
-- opaque-key tests below are the regression guard.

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
	mock.load("planning/htn.lua")
	mock.load("managers/teamwork.lua")
	return _G.AutoLootBots
end

-- A bot whose key() is an opaque engine key by default -- the in-game type.
local function bot(name, opts)
	opts = opts or {}
	local key = opts.plain and name or mock.opaque_key(name)
	return { _alive = true, key = function() return key end, _key = key }
end

local function steps(...)
	local out = {}
	for _, name in ipairs({ ... }) do out[#out + 1] = { task = name } end
	return out
end

-- Stand up the world model and planner around a crew.
local function crew(ALB, bots, plan_steps)
	ALB.world_model = { snapshot = function()
		return { in_heist = true, t = 0, loud = true,
			threat = { level = "safe", intensity = 0 },
			team = { allies = bots, players = {}, bots = bots, downed = {},
				available = bots, carrying = {}, bot_count = #bots, downed_count = 0 },
			loot = { loose = 0, has_work = false },
			escape = { available = false, kinds = {} }, nav_ready = true, dests = 0 }
	end }
	ALB.mission_plan = { steps = function() return plan_steps or {} end }
end

--== roles from the plan (pure) ==============================================

T.test("needed_roles maps plan steps to roles in plan order", function()
	local ALB = load()
	local TW = ALB.teamwork
	local roles = TW.needed_roles(steps("revive", "fix_drill", "collect_loot"))
	T.eq(table.concat(roles, ","), "support,anchor,looter")
end)

T.test("needed_roles deduplicates without reordering", function()
	local ALB = load()
	local roles = ALB.teamwork.needed_roles(
		steps("collect_loot", "deliver_loot", "stage_loot", "revive"))
	T.eq(table.concat(roles, ","), "looter,support",
		"three loot steps still only call for one looter role")
end)

T.test("needed_roles ignores a step it has no role for", function()
	local ALB = load()
	local roles = ALB.teamwork.needed_roles(steps("collect_loot", "invent_teleporter"))
	T.eq(table.concat(roles, ","), "looter")
end)

T.test("needed_roles of an empty plan is empty", function()
	local ALB = load()
	T.eq(#ALB.teamwork.needed_roles({}), 0)
	T.eq(#ALB.teamwork.needed_roles(nil), 0)
end)

--== role assignment (pure) ==================================================

T.test("assign_roles covers each needed role once, then defaults the rest", function()
	local ALB = load()
	local out = ALB.teamwork.assign_roles(4, { "support", "anchor" }, "looter")
	T.eq(table.concat(out, ","), "support,anchor,looter,looter")
end)

T.test("assign_roles with more roles than bots covers the most important first", function()
	-- needed_roles is in plan order, and the plan is in priority order, so
	-- truncating from the end drops the least urgent concern.
	local ALB = load()
	local out = ALB.teamwork.assign_roles(2, { "support", "anchor", "scout" }, "looter")
	T.eq(table.concat(out, ","), "support,anchor")
end)

T.test("assign_roles with no needed roles gives everyone the default", function()
	local ALB = load()
	T.eq(table.concat(ALB.teamwork.assign_roles(3, {}, "looter"), ","), "looter,looter,looter")
end)

T.test("assign_roles with no bots returns nothing", function()
	local ALB = load()
	T.eq(#ALB.teamwork.assign_roles(0, { "support" }, "looter"), 0)
end)

--== overload (pure) =========================================================

T.test("detect_overload reports owners past the threshold", function()
	local ALB = load()
	local over = ALB.teamwork.detect_overload({ a = 1, b = 4, c = 3 }, 3)
	T.eq(#over, 1)
	T.eq(over[1], "b")
end)

T.test("detect_overload reports nobody when everyone is within the threshold", function()
	local ALB = load()
	T.eq(#ALB.teamwork.detect_overload({ a = 1, b = 3 }, 3), 0)
end)

--== the manager: roles ======================================================

T.test("tick assigns a role to every bot and publishes the map", function()
	local ALB = load()
	local a, b = bot("A"), bot("B")
	crew(ALB, { a, b }, steps("revive", "collect_loot"))
	ALB.teamwork:tick(0)
	T.eq(ALB.teamwork:role_of(a:key()), "support")
	T.eq(ALB.teamwork:role_of(b:key()), "looter")
	T.truthy(ALB.blackboard:get("team_roles"))
end)

T.test("roles are keyed by the raw engine key, so a consumer can look up by bot:key()", function()
	local ALB = load()
	local a = bot("A")
	crew(ALB, { a }, steps("collect_loot"))
	ALB.teamwork:tick(0)
	local map = ALB.blackboard:get("team_roles")
	T.eq(map[a:key()], "looter", "lookup must work with the key the engine hands back")
end)

T.test("role assignment is stable when the roster arrives in a different order", function()
	-- Bots swapping roles every scan because the engine listed them differently
	-- would look exactly like the AI being indecisive.
	local ALB = load()
	local a, b, c = bot("A"), bot("B"), bot("C")
	crew(ALB, { a, b, c }, steps("revive", "fix_drill", "collect_loot"))
	ALB.teamwork:tick(0)
	local first = { ALB.teamwork:role_of(a:key()), ALB.teamwork:role_of(b:key()),
		ALB.teamwork:role_of(c:key()) }

	crew(ALB, { c, a, b }, steps("revive", "fix_drill", "collect_loot"))
	ALB.teamwork:tick(1)
	T.eq(ALB.teamwork:role_of(a:key()), first[1])
	T.eq(ALB.teamwork:role_of(b:key()), first[2])
	T.eq(ALB.teamwork:role_of(c:key()), first[3])
end)

T.test("role_of is nil for a bot the layer has never seen", function()
	local ALB = load()
	crew(ALB, {}, {})
	ALB.teamwork:tick(0)
	T.eq(ALB.teamwork:role_of(mock.opaque_key("stranger")), nil)
end)

--== the manager: overload ===================================================

T.test("a bot holding too many claims is reported as overloaded", function()
	local ALB = load()
	local a, b = bot("A"), bot("B")
	crew(ALB, { a, b }, steps("collect_loot"))
	for i = 1, 4 do ALB.blackboard:claim("r" .. i, a:key()) end
	ALB.C.team_overload_claims = 3
	ALB.teamwork:tick(0)
	local over = ALB.blackboard:get("team_overloaded")
	T.eq(#over, 1)
	T.eq(over[1], a:key())
end)

T.test("a normally-loaded crew reports nobody overloaded", function()
	local ALB = load()
	local a = bot("A")
	crew(ALB, { a }, steps("collect_loot"))
	ALB.blackboard:claim("r1", a:key())
	ALB.teamwork:tick(0)
	T.eq(#ALB.blackboard:get("team_overloaded"), 0)
end)

--== the manager: orphaned claims ============================================

T.test("a claim held by a bot that is gone is reaped after confirmation", function()
	local ALB = load()
	local a = bot("A")
	local ghost = bot("GHOST")
	ALB.blackboard:claim("drill1", ghost:key())
	crew(ALB, { a }, steps("collect_loot"))
	ALB.C.team_orphan_confirm = 2

	ALB.teamwork:tick(0)
	T.truthy(ALB.blackboard:is_claimed("drill1"), "one sighting is not proof")
	ALB.teamwork:tick(1)
	T.falsy(ALB.blackboard:is_claimed("drill1"), "confirmed across scans, so released")
end)

T.test("a claim held by a live bot is never reaped", function()
	local ALB = load()
	local a = bot("A")
	ALB.blackboard:claim("drill1", a:key())
	crew(ALB, { a }, steps("collect_loot"))
	for t = 0, 6 do ALB.teamwork:tick(t) end
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

T.test("an orphan that reappears before confirmation is not reaped", function()
	-- A bot missing from one roster read (a state transition, a spawn hiccup) is
	-- not a dead bot, and treating it as one would drop live work.
	local ALB = load()
	local a, b = bot("A"), bot("B")
	ALB.blackboard:claim("drill1", b:key())
	ALB.C.team_orphan_confirm = 3

	crew(ALB, { a }, steps("collect_loot"))
	ALB.teamwork:tick(0)
	crew(ALB, { a, b }, steps("collect_loot"))
	ALB.teamwork:tick(1)
	crew(ALB, { a }, steps("collect_loot"))
	ALB.teamwork:tick(2)
	T.truthy(ALB.blackboard:is_claimed("drill1"), "the counter must reset on reappearance")
end)

T.test("nothing is reaped when the roster cannot be read", function()
	-- THE dangerous case: an unreadable roster makes every claim look orphaned.
	-- Releasing the crew's entire workload on the strength of that would be far
	-- worse than leaking a single claim.
	local ALB = load()
	local a = bot("A")
	ALB.blackboard:claim("drill1", a:key())
	ALB.world_model = { snapshot = function()
		return { in_heist = true, team = { allies = {}, bots = {}, downed = {} },
			loot = {}, threat = {}, escape = {} }
	end }
	ALB.mission_plan = { steps = function() return {} end }
	for t = 0, 6 do ALB.teamwork:tick(t) end
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

T.test("nothing is reaped outside a heist", function()
	local ALB = load()
	local a = bot("A")
	ALB.blackboard:claim("drill1", mock.opaque_key("GHOST"))
	ALB.world_model = { snapshot = function()
		return { in_heist = false, team = { allies = { a }, bots = { a }, downed = {} },
			loot = {}, threat = {}, escape = {} }
	end }
	ALB.mission_plan = { steps = function() return {} end }
	for t = 0, 6 do ALB.teamwork:tick(t) end
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

--== the regression guard ====================================================

T.test("raw engine keys are never compared -- the crash this module shipped once", function()
	-- mock.opaque_key raises on `<`, exactly as userdata does in-engine. If any
	-- ordering here touches a raw key rather than a tostring() projection, this
	-- test fails loudly instead of the manager silently doing nothing every scan.
	local ALB = load()
	local bots = {}
	for i = 1, 6 do bots[i] = bot("bot" .. i) end
	crew(ALB, bots, steps("revive", "fix_drill", "collect_loot", "go_escape"))
	for i = 1, 4 do ALB.blackboard:claim("r" .. i, bots[1]:key()) end

	local ok, err = pcall(function() ALB.teamwork:tick(0) end)
	T.truthy(ok, "sorting raw engine keys: " .. tostring(err))
	T.truthy(ALB.teamwork:role_of(bots[1]:key()), "and roles were actually assigned")
end)

T.test("the opaque key stand-in really does reject comparison", function()
	-- Guards the guard: if opaque_key ever became comparable, every test above
	-- would keep passing while defending nothing.
	local a, b = mock.opaque_key("a"), mock.opaque_key("b")
	T.raises(function() return a < b end, "opaque keys must not be orderable")
	T.raises(function() table.sort({ a, b }) end, "table.sort must reject them")
	T.eq(tostring(a), "key:a", "but tostring must give a stable projection")
end)

--== lifecycle ===============================================================

T.test("a disabled teamwork layer publishes nothing and reaps nothing", function()
	local ALB = load()
	local a = bot("A")
	ALB.blackboard:claim("drill1", mock.opaque_key("GHOST"))
	crew(ALB, { a }, steps("collect_loot"))
	ALB.settings.team_coordination = false
	for t = 0, 6 do ALB.teamwork:tick(t) end
	T.falsy(ALB.blackboard:get("team_roles"))
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

T.test("tick fails safe when the planner is absent", function()
	local ALB = load()
	local a = bot("A")
	crew(ALB, { a }, nil)
	ALB.mission_plan = nil
	local ok = pcall(function() ALB.teamwork:tick(0) end)
	T.truthy(ok)
	T.eq(ALB.teamwork:role_of(a:key()), "looter", "no plan means everyone defaults")
end)

T.test("on_stop clears roles so nothing leaks between heists", function()
	local ALB = load()
	local a = bot("A")
	crew(ALB, { a }, steps("collect_loot"))
	ALB.teamwork:tick(0)
	ALB.teamwork:on_stop()
	T.eq(ALB.teamwork:role_of(a:key()), nil)
	T.falsy(ALB.blackboard:get("team_roles"))
end)

T.test("teamwork registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "teamwork" then found = true end
	end
	T.truthy(found)
end)
