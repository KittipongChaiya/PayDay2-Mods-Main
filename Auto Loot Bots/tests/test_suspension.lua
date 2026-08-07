-- Auto Loot Bots :: unit tests for logistics suspension (v5.7)
--
-- The property this file exists to defend is the one the whole compatibility layer
-- rests on: a suspended bot KEEPS EVERYTHING. Its bag stays linked, its job stays
-- live, its reservation stays held, its interaction stays claimed and un-timed-out.
-- Suspension means "stop driving", never "give up".
--
-- The second property is that nothing suspends on its own. With no provider asking,
-- the mod behaves exactly as 5.6 did -- there is an INVARIANT section at the end
-- asserting that, because a suspension layer that engaged by itself would be a
-- silent way to stop bots looting.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/suspension.lua")
	return _G.AutoLootBots
end

local BOT_A, BOT_B = "botA", "botB"

--============================================================================
-- tokens and reference counting
--============================================================================

T.test("a bot is not suspended until something asks", function()
	local ALB = load()
	T.falsy(ALB.suspension:is_suspended(BOT_A))
	T.eq(ALB.suspension:count(), 0)
end)

T.test("requesting suspends, releasing resumes", function()
	local ALB = load()
	local token = ALB.suspension:request(BOT_A, { reason = "firefight", now = 10 })
	T.truthy(ALB.suspension:is_suspended(BOT_A))
	ALB.suspension:release(token, 12)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
end)

T.test("suspension is per bot, not global", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, { reason = "firefight" })
	T.truthy(ALB.suspension:is_suspended(BOT_A))
	T.falsy(ALB.suspension:is_suspended(BOT_B), "a second bot must be unaffected")
end)

T.test("two requesters cannot resume each other's suspension", function()
	-- The failure this prevents: a provider releases its hold, a bot that another
	-- system is still steering starts taking loot jobs, and two systems drive it.
	local ALB = load()
	local first = ALB.suspension:request(BOT_A, { reason = "combat", provider = "p1" })
	local second = ALB.suspension:request(BOT_A, { reason = "scripted", provider = "p2" })
	ALB.suspension:release(first)
	T.truthy(ALB.suspension:is_suspended(BOT_A), "still held by the second requester")
	ALB.suspension:release(second)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
end)

T.test("releasing the same token twice is harmless", function()
	local ALB = load()
	local token = ALB.suspension:request(BOT_A, {})
	T.truthy(ALB.suspension:release(token))
	T.falsy(ALB.suspension:release(token), "a spent token releases nothing")
	T.eq(ALB.suspension:count(), 0)
end)

T.test("releasing a foreign or malformed token is refused, not fatal", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, {})
	T.falsy(ALB.suspension:release(nil))
	T.falsy(ALB.suspension:release({}))
	T.falsy(ALB.suspension:release({ id = 999 }))
	T.truthy(ALB.suspension:is_suspended(BOT_A), "the real suspension survived")
end)

T.test("an invalid scope yields no token", function()
	local ALB = load()
	T.eq(ALB.suspension:request(nil, {}), nil)
	T.eq(ALB.suspension:count(), 0)
end)

T.test("a crew suspension covers every bot", function()
	local ALB = load()
	local token = ALB.suspension:request(ALB.suspension.CREW, { reason = "assault wave" })
	T.truthy(ALB.suspension:is_suspended(BOT_A))
	T.truthy(ALB.suspension:is_suspended(BOT_B))
	T.truthy(ALB.suspension:is_suspended("anyone at all"))
	ALB.suspension:release(token)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
end)

T.test("is_suspended names the reason and the provider responsible", function()
	-- Every log line about a stalled bot has to be able to say who stalled it.
	local ALB = load()
	ALB.suspension:request(BOT_A, { reason = "taking fire", provider = "some_mod" })
	local yes, reason, provider = ALB.suspension:is_suspended(BOT_A)
	T.truthy(yes)
	T.eq(reason, "taking fire")
	T.eq(provider, "some_mod")
end)

T.test("the oldest token is the one whose reason is reported", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, { reason = "first", provider = "p1" })
	ALB.suspension:request(BOT_A, { reason = "second", provider = "p2" })
	local _, reason = ALB.suspension:is_suspended(BOT_A)
	T.eq(reason, "first", "the reason must be what actually started the suspension")
end)

T.test("engine-style keys work as scopes and are never ordered", function()
	-- Bot keys are userdata in-engine. They are fine as table keys and fatal to
	-- sort, and this layer indexes by them on every scan.
	local ALB = load()
	local a, b = mock.opaque_key("A"), mock.opaque_key("B")
	local ok, err = pcall(function()
		ALB.suspension:request(a, { reason = "x" })
		ALB.suspension:request(b, { reason = "y" })
		ALB.suspension:request(a, { reason = "z" })
		return ALB.suspension:is_suspended(a)
	end)
	T.truthy(ok, "suspension ordered raw engine keys: " .. tostring(err))
	T.truthy(ALB.suspension:is_suspended(a))
	T.falsy(ALB.suspension:is_suspended(mock.opaque_key("C")))
end)

--============================================================================
-- provider-scoped release: the revocation path
--============================================================================

T.test("releasing by provider frees exactly that provider's holds", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, { provider = "dead_mod" })
	ALB.suspension:request(BOT_B, { provider = "dead_mod" })
	local other = ALB.suspension:request(BOT_A, { provider = "live_mod" })
	T.eq(ALB.suspension:release_by_provider("dead_mod"), 2)
	T.falsy(ALB.suspension:is_suspended(BOT_B), "the dead provider's hold is gone")
	T.truthy(ALB.suspension:is_suspended(BOT_A), "the live provider still holds bot A")
	ALB.suspension:release(other)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
end)

T.test("releasing by an unknown provider changes nothing", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, { provider = "real" })
	T.eq(ALB.suspension:release_by_provider("imaginary"), 0)
	T.eq(ALB.suspension:release_by_provider(nil), 0)
	T.truthy(ALB.suspension:is_suspended(BOT_A))
end)

T.test("release_all frees everything and reports how much", function()
	local ALB = load()
	ALB.suspension:request(BOT_A, { provider = "a" })
	ALB.suspension:request(BOT_B, { provider = "b" })
	ALB.suspension:request(ALB.suspension.CREW, { provider = "c" })
	T.eq(ALB.suspension:release_all(), 3)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
	T.falsy(ALB.suspension:is_suspended(BOT_B))
	T.eq(ALB.suspension:count(), 0)
end)

T.test("since reports when the current suspension began", function()
	-- The health monitor reads this to spot a provider sitting on work forever.
	local ALB = load()
	ALB.suspension:request(BOT_A, { now = 100 })
	ALB.suspension:request(BOT_A, { now = 140 })
	T.eq(ALB.suspension:since(BOT_A), 100, "the start of the suspension, not the latest hold")
	T.eq(ALB.suspension:since(BOT_B), nil)
end)

--============================================================================
-- events fire on the transition, not on every token
--============================================================================

local function record_events(ALB)
	local seen = {}
	ALB.events:subscribe(ALB.suspension.EVENT.SUSPENDED, "test", function(d)
		seen[#seen + 1] = { name = "suspended", data = d }
	end)
	ALB.events:subscribe(ALB.suspension.EVENT.RESUMED, "test", function(d)
		seen[#seen + 1] = { name = "resumed", data = d }
	end)
	return seen
end

T.test("suspending and resuming each announce exactly once", function()
	local ALB = load()
	local seen = record_events(ALB)
	local token = ALB.suspension:request(BOT_A, { reason = "fight", now = 5 })
	ALB.suspension:release(token, 9)
	T.eq(#seen, 2)
	T.eq(seen[1].name, "suspended")
	T.eq(seen[2].name, "resumed")
end)

T.test("a second hold on an already-suspended bot announces nothing", function()
	-- Downstream cares that the bot is unavailable, not how many reasons there are.
	local ALB = load()
	local seen = record_events(ALB)
	local a = ALB.suspension:request(BOT_A, {})
	local b = ALB.suspension:request(BOT_A, {})
	T.eq(#seen, 1, "expected one suspended event, got " .. #seen)
	ALB.suspension:release(a)
	T.eq(#seen, 1, "resuming must not be announced while another hold remains")
	ALB.suspension:release(b)
	T.eq(#seen, 2)
	T.eq(seen[2].name, "resumed")
end)

T.test("the resume event reports how long the bot was held", function()
	local ALB = load()
	local seen = record_events(ALB)
	local token = ALB.suspension:request(BOT_A, { now = 100 })
	ALB.suspension:release(token, 118)
	T.eq(seen[2].data.held, 18)
end)

T.test("events carry the resume point", function()
	local ALB = load()
	ALB.suspension:register_source("fake", function(key)
		return key == BOT_A and { kind = "loot_deliver", bag_key = "bag7" } or nil
	end)
	local seen = record_events(ALB)
	ALB.suspension:request(BOT_A, {})
	T.eq(seen[1].data.resume_point.kind, "loot_deliver")
	T.eq(seen[1].data.resume_point.bag_key, "bag7")
end)

T.test("suspension works with no event bus at all", function()
	-- The bus is loaded before this module in the real boot, but a suspension that
	-- depended on telemetry to function would be a badly-built suspension.
	local ALB = load()
	ALB.events = nil
	local token = ALB.suspension:request(BOT_A, {})
	T.truthy(ALB.suspension:is_suspended(BOT_A))
	ALB.suspension:release(token)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
end)

--============================================================================
-- resume points
--============================================================================

T.test("an unclaimed bot resumes to idle rather than to nothing", function()
	-- Always a table, so a caller never has to nil-check before reading .kind.
	local ALB = load()
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "idle")
	T.eq(ALB.suspension:resume_point(nil).kind, "idle")
end)

T.test("the first source to answer wins", function()
	local ALB = load()
	ALB.suspension:register_source("loot", function() return { kind = "loot_deliver" } end)
	ALB.suspension:register_source("interaction", function() return { kind = "interaction" } end)
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "loot_deliver",
		"loot registers first and must stay primary")
end)

T.test("a later source answers when the earlier one has nothing", function()
	local ALB = load()
	ALB.suspension:register_source("loot", function() return nil end)
	ALB.suspension:register_source("interaction", function() return { kind = "interaction" } end)
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "interaction")
end)

T.test("a throwing source costs its own detail, not the answer", function()
	local ALB = load()
	ALB.suspension:register_source("broken", function() error("probe exploded") end)
	ALB.suspension:register_source("working", function() return { kind = "interaction" } end)
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "interaction")
end)

T.test("a source returning junk is ignored", function()
	local ALB = load()
	ALB.suspension:register_source("junk", function() return { no_kind = true } end)
	ALB.suspension:register_source("good", function() return { kind = "loot_pickup" } end)
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "loot_pickup")
end)

T.test("re-registering a source id replaces it rather than stacking", function()
	local ALB = load()
	ALB.suspension:register_source("loot", function() return { kind = "loot_pickup" } end)
	ALB.suspension:register_source("loot", function() return { kind = "loot_deliver" } end)
	T.eq(ALB.suspension:resume_point(BOT_A).kind, "loot_deliver")
end)

T.test("malformed source registrations are refused", function()
	local ALB = load()
	T.falsy(ALB.suspension:register_source("", function() end))
	T.falsy(ALB.suspension:register_source("x", nil))
	T.falsy(ALB.suspension:register_source(nil, function() end))
end)

--============================================================================
-- diagnostics and teardown
--============================================================================

T.test("status reports plain rows only", function()
	-- A dump that crashes on a userdata is a dump nobody gets to read.
	local ALB = load()
	ALB.suspension:request(mock.opaque_key("A"),
		{ reason = "fight", provider = "mod", now = 10 })
	local rows = ALB.suspension:status(25)
	T.eq(#rows, 1)
	T.eq(type(rows[1].scope), "string")
	T.eq(type(rows[1].provider), "string")
	T.eq(rows[1].age, 15)
	local ok = pcall(function() return table.concat({ rows[1].scope, rows[1].reason }, " ") end)
	T.truthy(ok, "a status row must be printable")
end)

T.test("reset drops everything silently", function()
	-- At a heist boundary there is nothing left to resume into, so announcing a
	-- resume would hand listeners a picture of a world that no longer exists.
	local ALB = load()
	local seen = record_events(ALB)
	ALB.suspension:request(BOT_A, {})
	ALB.suspension:request(BOT_B, {})
	ALB.suspension:reset()
	T.eq(ALB.suspension:count(), 0)
	T.falsy(ALB.suspension:is_suspended(BOT_A))
	T.eq(#seen, 2, "reset must not emit resume events (2 suspends, no resumes)")
end)

T.test("describe summarises without naming engine keys", function()
	local ALB = load()
	T.eq(ALB.suspension:describe(), "nothing suspended")
	ALB.suspension:request(BOT_A, {})
	T.truthy(ALB.suspension:describe():find("1 token"))
end)

--============================================================================
-- the enforcement points
--============================================================================
-- Suspension is only worth anything if the subsystems that drive bots actually
-- consult it. Each of these exercises one of them against the real module.

local function with_sensors()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	return _G.AutoLootBots
end

local function fake_unit(name)
	local key = mock.opaque_key(name)
	local objective = nil
	return {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(0, 0, 0) end,
		movement = function() return { carrying_bag = function() return false end } end,
		character_damage = function() return {} end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function(_, o) objective = o end,
			objective = function() return objective end,
		} end,
	}
end

T.test("a suspended bot is not offered new loot work", function()
	local ALB = with_sensors()
	local unit = fake_unit("A")
	T.truthy(ALB.bots.can_take_new_job(unit), "the bot should start available")
	local token = ALB.suspension:request(unit:key(), { reason = "combat" })
	T.falsy(ALB.bots.can_take_new_job(unit), "a suspended bot must not be handed a bag")
	ALB.suspension:release(token)
	T.truthy(ALB.bots.can_take_new_job(unit), "and must be available again afterwards")
end)

T.test("a suspended carrier is not re-driven", function()
	local ALB = with_sensors()
	local unit = fake_unit("A")
	T.truthy(ALB.bots.can_resume(unit))
	local token = ALB.suspension:request(unit:key(), { reason = "combat" })
	T.falsy(ALB.bots.can_resume(unit))
	ALB.suspension:release(token)
	T.truthy(ALB.bots.can_resume(unit))
end)

T.test("a crew suspension takes every bot out of the pool at once", function()
	local ALB = with_sensors()
	local a, b = fake_unit("A"), fake_unit("B")
	local token = ALB.suspension:request(ALB.suspension.CREW, { reason = "assault" })
	T.falsy(ALB.bots.can_take_new_job(a))
	T.falsy(ALB.bots.can_take_new_job(b))
	ALB.suspension:release(token)
	T.truthy(ALB.bots.can_take_new_job(a))
	T.truthy(ALB.bots.can_take_new_job(b))
end)

--== the interaction freeze ==================================================

local function with_interaction()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("nav/placement.lua")
	mock.load("interaction/fsm.lua")
	mock.load("managers/interaction.lua")
	local ALB = _G.AutoLootBots
	ALB.nav = { data_from_pos = function(p) return { nav_seg = 1, area = {}, pos = p } end }
	ALB.bots.current_objective = function(u)
		local ok, o = pcall(function() return u:brain():objective() end)
		return ok and o or nil
	end
	return ALB
end

-- A target the bot can never reach, so the instance sits in NAVIGATE and its
-- timeouts are the only thing that can end it. That makes the freeze observable.
local function unreachable_definition(ALB)
	local target = { key = "t1", pos = _G.Vector3(50000, 0, 0) }
	ALB.interaction:register_definition({
		id = "frozen_test",
		discover = function() return { target } end,
		interaction_pos = function(t) return t.pos end,
		exists = function() return true end,
		still_needed = function() return true end,
		can_interact = function() return true end,
		begin = function() return true end,
		interaction_done = function() return true end,
		range = 200,
	})
	return target
end

T.test("a frozen instance holds its reservation and never times out", function()
	-- The alternative -- failing the instance while its bot is in a fight -- hands
	-- the target to somebody else and throws away the walk already done.
	local ALB = with_interaction()
	unreachable_definition(ALB)
	local unit = fake_unit("A")
	ALB.bots.available = function() return { unit } end

	ALB.interaction:tick(0)      -- claim + RESERVED
	ALB.interaction:tick(0.4)    -- -> NAVIGATE
	T.eq(ALB.interaction:active_count(), 1, "the instance should be under way")
	T.eq(ALB.blackboard:owner_of("t1"), unit:key(), "the target must be claimed")

	local token = ALB.suspension:request(unit:key(), { reason = "combat" })
	-- Well past nav_timeout (8s) and reach_timeout (15s): unfrozen, this would
	-- have failed several times over.
	local t = 0.4
	for _ = 1, 100 do
		t = t + 0.4
		ALB.interaction:tick(t)
	end
	T.eq(ALB.interaction:active_count(), 1, "a frozen instance must not time out")
	T.eq(ALB.blackboard:owner_of("t1"), unit:key(), "and must still hold its claim")

	ALB.suspension:release(token)
	-- Once unfrozen the ordinary bounds apply again, so it fails as it always would.
	for _ = 1, 100 do
		t = t + 0.4
		ALB.interaction:tick(t)
	end
	T.eq(ALB.interaction:active_count(), 0, "after resuming, the timeouts apply again")
end)

T.test("freezing does not stop other bots' instances advancing", function()
	local ALB = with_interaction()
	local reachable = { key = "t_ok", pos = _G.Vector3(0, 0, 0) }
	local needs = true
	ALB.interaction:register_definition({
		id = "reachable_test",
		discover = function() return { reachable } end,
		interaction_pos = function(t) return t.pos end,
		exists = function() return true end,
		still_needed = function() return needs end,
		can_interact = function() return true end,
		begin = function() needs = false; return true end,
		interaction_done = function() return true end,
		range = 5000,
	})
	local frozen, worker = fake_unit("Frozen"), fake_unit("Worker")
	ALB.suspension:request(frozen:key(), { reason = "combat" })
	ALB.bots.available = function() return { frozen, worker } end

	local t = 0
	for _ = 1, 20 do
		ALB.interaction:tick(t)
		t = t + 0.4
	end
	T.falsy(needs, "the unsuspended bot must still have done the work")
end)

T.test("the driver reports what a suspended bot was in the middle of", function()
	local ALB = with_interaction()
	unreachable_definition(ALB)
	local unit = fake_unit("A")
	ALB.bots.available = function() return { unit } end
	ALB.interaction:tick(0)
	ALB.interaction:tick(0.4)

	local point = ALB.suspension:resume_point(unit:key())
	T.eq(point.kind, "interaction")
	T.eq(point.definition, "frozen_test")
	T.eq(point.target_key, "t1")
	T.eq(type(point.state), "string", "the resume point must carry only plain values")
end)

--============================================================================
-- INVARIANT: nothing suspends by itself
--============================================================================

T.test("INVARIANT: no request means no suspension, ever", function()
	-- With no combat provider installed there is nobody to call request(), so this
	-- layer is inert and every gate that consults it resolves exactly as 5.6.
	local ALB = load()
	for _, key in ipairs({ BOT_A, BOT_B, "crew-ish", mock.opaque_key("X") }) do
		T.falsy(ALB.suspension:is_suspended(key))
	end
	T.falsy(ALB.suspension:any())
	T.eq(ALB.suspension:describe(), "nothing suspended")
end)
