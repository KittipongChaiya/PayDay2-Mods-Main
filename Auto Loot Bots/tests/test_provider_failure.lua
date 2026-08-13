-- Auto Loot Bots :: provider failure and fallback regressions (v5.7)
--
-- Six ways a combat-AI mod can stop being trustworthy, and one assertion repeated
-- for each of them: NOTHING IS STRANDED.
--
-- After the failure, in the same scan:
--   * every capability it held is back with the built-in provider;
--   * every suspension token it held is released;
--   * every bot it was holding is available for loot work again;
--   * every carried bag is still linked and its job still live;
--   * every reservation is still held;
--   * every frozen interaction instance still owns its target and resumes.
--
-- This is the promise that makes delegation safe to accept. A layer that could
-- lose a bag when another mod crashed would not be worth having, however elegant
-- the handover looked when it worked.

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
	mock.load("sensors.lua")
	mock.load("nav/placement.lua")
	mock.load("intel/danger.lua")
	mock.load("interaction/fsm.lua")
	mock.load("managers/interaction.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	mock.load("providers/health.lua")
	mock.load("providers/registry.lua")
	mock.load("providers/bridge.lua")
	local ALB = _G.AutoLootBots
	ALB.nav = { data_from_pos = function(p) return { nav_seg = 1, area = {}, pos = p } end }
	ALB.bots.current_objective = function(u)
		local ok, o = pcall(function() return u:brain():objective() end)
		return ok and o or nil
	end
	return ALB
end

local function bot(name)
	local key = mock.opaque_key(name)
	local objective = nil
	return {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(0, 0, 0) end,
		movement = function() return { carrying_bag = function() return true end } end,
		character_damage = function() return {} end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function(_, o) objective = o end,
			objective = function() return objective end,
		} end,
	}
end

local function set_danger(ALB, value)
	ALB.threat = { danger_at = function() return value end,
		level = function() return "high" end, intensity = function() return value end }
end

-- A bot mid-haul with a live job and a reserved bag, plus a live interaction
-- instance on a second bot. This is the state that must survive a provider dying.
local function world_under_way(ALB)
	local hauler, worker = bot("Hauler"), bot("Worker")
	local bag_key = mock.opaque_key("bag1")

	ALB.jobs = { by_bot = {} }
	ALB.jobs.by_bot[hauler:key()] = {
		id = 1, bot_unit = hauler, bot_key = hauler:key(),
		bag_key = bag_key, phase = "deliver", dest = { kind = "escape" },
	}
	ALB.assignment = { reserved = { [bag_key] = hauler:key() } }
	ALB.suspension:register_source("loot", function(key)
		local job = ALB.jobs.by_bot[key]
		if not job then return nil end
		return { kind = "loot_deliver", job_id = job.id, phase = job.phase }
	end)

	-- An interaction the worker can never reach, so nothing but a deliberate
	-- decision can end it. The phase budgets are set far beyond any test's span:
	-- what is being observed is whether the CLAIM survives a provider failing, not
	-- whether an unreachable drill eventually gives up (it does, and there is a
	-- test for that in test_interaction.lua).
	local target = { key = "drill1", pos = _G.Vector3(50000, 0, 0) }
	ALB.interaction:register_definition({
		id = "drill_test",
		cfg = { nav_timeout = 600, reach_timeout = 600, acquire_timeout = 600 },
		discover = function() return { target } end,
		interaction_pos = function(t) return t.pos end,
		exists = function() return true end,
		still_needed = function() return true end,
		can_interact = function() return true end,
		begin = function() return true end,
		interaction_done = function() return true end,
		range = 200,
	})
	ALB.bots.all_bots = function() return { hauler, worker } end
	ALB.bots.available = function() return { worker } end
	ALB.interaction:tick(0)
	ALB.interaction:tick(0.4)

	return hauler, worker, bag_key
end

local function activate(ALB, over)
	local d = { id = "ext", name = "External AI", api_version = 1,
		capabilities = { "engage", "retreat" } }
	for k, v in pairs(over or {}) do d[k] = v end
	ALB.combat_ai:register_provider(d)
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(0.4)
	return d
end

-- Advance every manager together, in the order the controller drives them, for as
-- many scans as the interval covers.
--
-- Ticking them together matters: the interaction driver measures its phase budgets
-- against the time it last saw, so skipping scans while a bot is suspended would
-- hand it one enormous delta and time the instance out for a reason that cannot
-- happen in a running game.
--
-- `opts.beat` keeps the provider heartbeating throughout, for the tests where the
-- failure being provoked is something OTHER than silence. Without it every test
-- would end up testing the heartbeat timeout by accident.
local function advance(ALB, from, to, opts)
	opts = opts or {}
	local step = opts.step or 0.4
	local t = from
	while t < to do
		t = math.min(t + step, to)
		if opts.beat then ALB.combat_ai:heartbeat("ext") end
		ALB.combat_ai:tick(t)
		ALB.combat_bridge:tick(t)
		ALB.interaction:tick(t)
	end
	return t
end

-- The assertion made after every failure mode below.
local function assert_nothing_stranded(ALB, hauler, worker, bag_key, label)
	T.eq(ALB.suspension:count(), 0, label .. ": suspensions were left behind")
	T.falsy(ALB.suspension:is_suspended(hauler:key()), label .. ": hauler still suspended")
	T.falsy(ALB.suspension:is_suspended(worker:key()), label .. ": worker still suspended")

	T.truthy(ALB.combat_ai:serves("retreat"), label .. ": survival was not restored")
	T.truthy(ALB.combat_ai:serves("regroup"), label .. ": regroup was not restored")
	T.eq(ALB.combat_ai:owner_of("engage"), "alb_builtin",
		label .. ": engage did not return to the built-in brain")

	T.truthy(ALB.jobs.by_bot[hauler:key()], label .. ": the haul was lost")
	T.eq(ALB.jobs.by_bot[hauler:key()].phase, "deliver", label .. ": the haul changed phase")
	T.eq(ALB.assignment.reserved[bag_key], hauler:key(),
		label .. ": the bag reservation was dropped")

	T.eq(ALB.interaction:active_count(), 1, label .. ": the interaction was abandoned")
	T.eq(ALB.blackboard:owner_of("drill1"), worker:key(),
		label .. ": the interaction claim was lost")

	-- `can_resume`, not `can_take_new_job`: the hauler has a bag in its hands, and a
	-- carrier is never a candidate for NEW work. What must be true is that the
	-- controller will drive its delivery again.
	T.truthy(ALB.bots.can_resume(hauler), label .. ": the hauler is still frozen out")
end

--============================================================================
-- 1. silence
--============================================================================

T.test("a provider that goes silent strands nothing", function()
	local ALB = load()
	local hauler, worker, bag_key = world_under_way(ALB)
	activate(ALB)
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(hauler:key()), "setup: the bot should be delegated")

	advance(ALB, 1, 20)           -- no heartbeat, past the timeout
	assert_nothing_stranded(ALB, hauler, worker, bag_key, "silence")
end)

--============================================================================
-- 2. a throwing callback
--============================================================================

T.test("a provider whose callbacks keep throwing strands nothing", function()
	local ALB = load()
	local hauler, worker, bag_key = world_under_way(ALB)
	activate(ALB, { is_busy = function() error("boom") end })
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)

	local d = ALB.combat_ai:provider("ext")
	for _ = 1, 3 do ALB.provider_health:call(d, "is_busy") end
	ALB.combat_ai:heartbeat("ext")
	advance(ALB, 1, 2)
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.FAILED)
	assert_nothing_stranded(ALB, hauler, worker, bag_key, "strikes")
end)

--============================================================================
-- 3. a crash inside on_suspend
--============================================================================

T.test("a provider that crashes while taking a bot does not keep it", function()
	-- The nastiest ordering: the token exists before the callback runs, so a naive
	-- implementation leaves a bot suspended by a provider that never learned it had
	-- one -- and then nothing will ever release it, because the provider does not
	-- know it has anything to release.
	local ALB = load()
	local hauler, worker, bag_key = world_under_way(ALB)
	activate(ALB, { on_suspend = function() error("crashed on handover") end })

	set_danger(ALB, 9)
	local t = advance(ALB, 0.4, 1.0, { beat = true })
	T.truthy(ALB.suspension:is_suspended(hauler:key()),
		"the hold must be real even though the handover crashed -- the token exists " ..
		"before the callback runs, and it is ours to release either way")

	T.truthy(ALB.provider_health:strikes("ext") > 0, "the crash must be counted")

	-- One crash is not a condemnation -- a bad frame during a level transition
	-- should not cost a mod its job. Enough of them is: let the fight end and start
	-- again, so the provider crashes on the next handover too.
	set_danger(ALB, 0)
	t = advance(ALB, t, t + 5, { beat = true })
	T.falsy(ALB.suspension:is_suspended(hauler:key()),
		"the bot must come back on its own despite the crashed handover")

	set_danger(ALB, 9)
	t = advance(ALB, t, t + 2, { beat = true })
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.FAILED,
		"crashing on every handover must eventually count against a provider")
	assert_nothing_stranded(ALB, hauler, worker, bag_key, "crash in on_suspend")
end)

--============================================================================
-- 4. a contract violation
--============================================================================

T.test("a provider that sits on a bot forever loses everything", function()
	local ALB = load()
	local hauler, worker, bag_key = world_under_way(ALB)
	activate(ALB)
	set_danger(ALB, 99)           -- never calms down, so only the breach can end it
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(hauler:key()))

	-- A provider that keeps beating throughout: only the breach can end this.
	local past = advance(ALB, 1, 1 + ALB.C.combat_hold_max + 1, { beat = true })
	past = advance(ALB, past, past + 1, { beat = true })
	T.eq(ALB.combat_ai:state_of("ext"), ALB.provider_lifecycle.STATE.FAILED)
	assert_nothing_stranded(ALB, hauler, worker, bag_key, "contract violation")
end)

--============================================================================
-- 5. unregistering mid-suspension
--============================================================================

T.test("a provider that unloads mid-fight strands nothing", function()
	local ALB = load()
	local hauler, worker, bag_key = world_under_way(ALB)
	activate(ALB)
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(hauler:key()))

	ALB.combat_ai:unregister("ext", "mod unloaded")
	advance(ALB, 1, 2)
	assert_nothing_stranded(ALB, hauler, worker, bag_key, "unregistered")
end)

--============================================================================
-- 6. the heist ending mid-suspension
--============================================================================

T.test("a heist ending mid-suspension leaves nothing held", function()
	local ALB = load()
	local hauler = world_under_way(ALB)
	activate(ALB)
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)
	T.truthy(ALB.suspension:is_suspended(hauler:key()))

	ALB.combat_bridge:on_stop()
	ALB.combat_ai:on_stop()
	T.eq(ALB.suspension:count(), 0)
	T.eq(ALB.combat_ai:count(), 0, "external providers do not survive a heist")
	T.truthy(ALB.combat_ai:serves("retreat"))
end)

--============================================================================
-- recovery after a failure
--============================================================================

T.test("a recovered provider can take bots again, but not immediately", function()
	local ALB = load()
	local hauler = world_under_way(ALB)
	activate(ALB)
	set_danger(ALB, 9)
	ALB.combat_bridge:tick(1)

	ALB.combat_ai:tick(20)          -- silence: failed
	ALB.combat_bridge:tick(20)
	T.falsy(ALB.suspension:is_suspended(hauler:key()))

	-- Beating again: probation, and during probation it owns nothing, so the bridge
	-- has nobody to delegate to.
	ALB.combat_ai:heartbeat("ext"); ALB.combat_ai:tick(21)
	ALB.combat_bridge:tick(21)
	T.falsy(ALB.suspension:is_suspended(hauler:key()), "no ownership during probation")

	for i = 22, 25 do
		ALB.combat_ai:heartbeat("ext")
		ALB.combat_ai:tick(i)
	end
	T.eq(ALB.combat_ai:owner_of("engage"), "ext", "probation served")
	ALB.combat_bridge:tick(26)
	T.truthy(ALB.suspension:is_suspended(hauler:key()), "and it can take bots again")
end)

T.test("a failure is announced so a player can see what happened", function()
	local ALB = load()
	world_under_way(ALB)
	activate(ALB)
	local seen = {}
	ALB.events:subscribe(ALB.provider_contract.EVENT.PROVIDER_REVOKED, "test",
		function(d) seen[#seen + 1] = d end)
	ALB.combat_ai:tick(20)
	T.eq(#seen, 1)
	T.eq(seen[1].provider, "ext")
	T.truthy(seen[1].reason)
end)
