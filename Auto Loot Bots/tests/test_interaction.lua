-- Auto Loot Bots :: unit tests for the interaction driver (v5 execution)
--
-- The FSM decides; this drives. The tests below concentrate on the guarantees
-- that exist because each was a way v4 could strand a target: one owner per
-- target, the claim released on EVERY terminal, a cooldown after a failure, the
-- bot's objective cleared when we are done with it, and every ending counted by
-- reason so "why do drills not get fixed" has an answer.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	-- v5.7: the driver snaps its move objective through the shared placement rule
	-- rather than carrying its own copy of it.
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

local function P(x) return _G.Vector3(x or 0, 0, 0) end

local function bot(name, x)
	local key = mock.opaque_key(name)
	local objective = nil
	local b
	b = {
		_alive = true, _x = x or 0,
		key = function() return key end,
		position = function() return P(b._x) end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function(_, o) objective = o end,
			objective = function() return objective end,
		} end,
	}
	b._objective = function() return objective end
	return b
end

-- A target plus a definition over it. `state` is mutable so a test can make the
-- world change mid-run, which is the whole point of the VALIDATE and VERIFY
-- phases.
local function definition(ALB, opts)
	opts = opts or {}
	local state = { needs = true, exists = true, began_count = 0, done = opts.done ~= false }
	local target = { key = "t1", pos = P(opts.x or 0), state = state }
	local def = {
		id = opts.id or "test_def",
		enabled = function() return opts.enabled ~= false end,
		in_place = opts.in_place,
		discover = function() return state.exists and { target } or {} end,
		interaction_pos = function(t) return t.pos end,
		exists = function() return state.exists end,
		still_needed = function() return state.needs end,
		can_interact = function() return opts.can_interact ~= false end,
		begin = function()
			state.began_count = state.began_count + 1
			if opts.begin_fails then return false end
			if opts.fix_on_begin ~= false then state.needs = false end
			return true
		end,
		interaction_done = function() return state.done end,
		range = 200,
	}
	ALB.interaction:register_definition(def)
	return state, target, def
end

-- Run the driver until the instance ends or the budget runs out.
local function run(ALB, bots, steps, dt)
	ALB.bots.available = function() return bots end
	local t = 0
	for _ = 1, steps or 20 do
		ALB.interaction:tick(t)
		t = t + (dt or 0.4)
		if ALB.interaction:active_count() == 0 and t > 0.4 then return t end
	end
	return t
end

--== registration ============================================================

T.test("a definition missing a required function is rejected", function()
	local ALB = load()
	for _, missing in ipairs({ "discover", "exists", "still_needed",
		"can_interact", "begin", "interaction_done" }) do
		local def = {
			id = "d", discover = function() return {} end,
			interaction_pos = function() end, exists = function() end,
			still_needed = function() end, can_interact = function() end,
			begin = function() end, interaction_done = function() end,
		}
		def[missing] = nil
		T.eq(ALB.interaction:register_definition(def), nil,
			"a definition without " .. missing .. " must not register")
	end
end)

T.test("a travelling definition without interaction_pos is rejected", function()
	local ALB = load()
	T.eq(ALB.interaction:register_definition({
		id = "d", discover = function() return {} end, exists = function() end,
		still_needed = function() end, can_interact = function() end,
		begin = function() end, interaction_done = function() end,
	}), nil)
end)

T.test("an in-place definition needs no interaction_pos", function()
	local ALB = load()
	T.truthy(ALB.interaction:register_definition({
		id = "d", in_place = true, discover = function() return {} end,
		exists = function() end, still_needed = function() end,
		can_interact = function() end, begin = function() end,
		interaction_done = function() end,
	}))
end)

T.test("registering the same id twice replaces rather than duplicates", function()
	local ALB = load()
	definition(ALB, { id = "same" })
	definition(ALB, { id = "same" })
	T.eq(ALB.interaction:count(), 1)
end)

T.test("the driver is inert with no definitions registered", function()
	local ALB = load()
	ALB.bots.available = function() return { bot("A") } end
	T.eq(ALB.interaction:tick(0), 0)
end)

--== the happy path ==========================================================

T.test("a bot is sent to the target, acts on it, and the instance completes", function()
	local ALB = load()
	local state = definition(ALB, { x = 100 })
	local b = bot("A", 100)               -- already within range
	run(ALB, { b })
	T.eq(state.began_count, 1, "the interaction ran exactly once")
	T.eq(ALB.interaction:active_count(), 0, "and the instance was cleaned up")
	T.truthy(ALB.interaction:telemetry().verified, "completion is recorded by reason")
end)

T.test("the bot is given a move objective toward the target", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	local b = bot("A", 0)
	ALB.bots.available = function() return { b } end
	ALB.interaction:tick(0)
	ALB.interaction:tick(0.4)             -- reserved -> navigate issues the move
	local obj = b._objective()
	T.truthy(obj, "the bot must actually be sent somewhere")
	T.eq(obj.alb_task, "test_def", "tagged so the loot scheduler treats it as busy")
	T.eq(obj.pos.x, 9000)
end)

T.test("an in-place interaction never issues a move", function()
	local ALB = load()
	definition(ALB, { in_place = true, x = 9000 })
	local b = bot("A", 0)
	run(ALB, { b })
	T.eq(b._objective(), nil, "the bot acts where it stands")
end)

--== one owner per target ====================================================

T.test("two bots never take the same target", function()
	local ALB = load()
	definition(ALB, { x = 100 })
	local a, b = bot("A", 100), bot("B", 110)
	ALB.bots.available = function() return { a, b } end
	ALB.interaction:tick(0)
	T.eq(ALB.interaction:active_count(), 1)
end)

T.test("the target is claimed on the shared blackboard, with its reason", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	local a = bot("A", 0)
	ALB.bots.available = function() return { a } end
	ALB.interaction:tick(0)
	T.eq(ALB.blackboard:owner_of("t1"), a:key())
	T.eq(ALB.blackboard:meta_of("t1").intent, "test_def")
end)

T.test("a target already claimed elsewhere is not assigned", function()
	local ALB = load()
	definition(ALB, { x = 100 })
	ALB.blackboard:claim("t1", mock.opaque_key("someone_else"))
	ALB.bots.available = function() return { bot("A", 100) } end
	ALB.interaction:tick(0)
	T.eq(ALB.interaction:active_count(), 0)
end)

--== the claim is released on EVERY terminal =================================

T.test("the claim is released when the work completes", function()
	local ALB = load()
	definition(ALB, { x = 100 })
	run(ALB, { bot("A", 100) })
	T.falsy(ALB.blackboard:is_claimed("t1"), "a finished target must return to the pool")
end)

T.test("the claim is released when the bot goes down", function()
	-- v4 held the reservation until the task timeout; the target sat untouched.
	local ALB = load()
	definition(ALB, { x = 9000 })
	local b = bot("A", 0)
	ALB.bots.available = function() return { b } end
	ALB.interaction:tick(0)
	T.truthy(ALB.blackboard:is_claimed("t1"))
	b._alive = false
	ALB.interaction:tick(0.4)
	T.falsy(ALB.blackboard:is_claimed("t1"), "a dead bot must not keep a target locked")
	T.truthy(ALB.interaction:telemetry().bot_invalid)
end)

T.test("the claim is released when the target disappears", function()
	local ALB = load()
	local state = definition(ALB, { x = 9000 })
	ALB.bots.available = function() return { bot("A", 0) } end
	ALB.interaction:tick(0)
	state.exists = false
	ALB.interaction:tick(0.4)
	T.falsy(ALB.blackboard:is_claimed("t1"))
	T.truthy(ALB.interaction:telemetry().target_gone)
end)

T.test("the claim is released when the interaction cannot start", function()
	local ALB = load()
	definition(ALB, { x = 100, begin_fails = true })
	run(ALB, { bot("A", 100) })
	T.falsy(ALB.blackboard:is_claimed("t1"))
	T.truthy(ALB.interaction:telemetry().begin_failed)
end)

T.test("the claim is released when the effect never lands", function()
	-- begin() reports success but the target still needs work: the FSM's VERIFY
	-- phase catches it instead of counting a phantom repair.
	local ALB = load()
	definition(ALB, { x = 100, fix_on_begin = false })
	run(ALB, { bot("A", 100) }, 40)
	T.falsy(ALB.blackboard:is_claimed("t1"))
	T.truthy(ALB.interaction:telemetry().not_verified)
end)

--== cooldown after a failure ================================================

T.test("a failed target goes on cooldown instead of being retried at once", function()
	local ALB = load()
	definition(ALB, { x = 100, begin_fails = true })
	local b = bot("A", 100)
	run(ALB, { b }, 10)
	T.truthy(ALB.interaction:in_cooldown("t1", 1), "an instant retry just fails again")
	T.falsy(ALB.interaction:in_cooldown("t1", 999))
end)

T.test("a completed target is not put on cooldown", function()
	local ALB = load()
	definition(ALB, { x = 100 })
	run(ALB, { bot("A", 100) })
	T.falsy(ALB.interaction:in_cooldown("t1", 1))
end)

--== the bot is handed back ==================================================

T.test("our objective is cleared when the instance ends", function()
	local ALB = load()
	definition(ALB, { x = 100 })
	local b = bot("A", 100)
	run(ALB, { b })
	T.eq(b._objective(), nil, "the bot must rejoin the loot pool, not stand there")
end)

T.test("an objective that is not ours is never stomped", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	local b = bot("A", 0)
	ALB.bots.available = function() return { b } end
	ALB.interaction:tick(0)
	ALB.interaction:tick(0.4)
	-- A player order replaces ours mid-run.
	b.brain = function() return {
		is_available_for_assignment = function() return true end,
		set_objective = function() error("must not be called") end,
		objective = function() return { alb_task = nil, player = true } end,
	} end
	b._alive = false                         -- force a terminal
	local ok = pcall(function() ALB.interaction:tick(0.8) end)
	T.truthy(ok, "clearing must not touch somebody else's objective")
end)

--== validate: the world can change mid-walk =================================

T.test("a target fixed while the bot walks over completes quietly", function()
	local ALB = load()
	local state = definition(ALB, { x = 9000 })
	local b = bot("A", 0)
	ALB.bots.available = function() return { b } end
	ALB.interaction:tick(0)
	ALB.interaction:tick(0.4)
	b._x = 9000                              -- arrives
	state.needs = false                      -- ...but a player already fixed it
	for i = 2, 8 do ALB.interaction:tick(i * 0.4) end
	T.eq(state.began_count, 0, "acting on finished work is wasted effort")
	T.truthy(ALB.interaction:telemetry().already_done)
end)

--== gating + lifecycle ======================================================

T.test("a disabled definition contributes nothing", function()
	local ALB = load()
	definition(ALB, { x = 100, enabled = false })
	ALB.bots.available = function() return { bot("A", 100) } end
	ALB.interaction:tick(0)
	T.eq(ALB.interaction:active_count(), 0)
end)

T.test("a disabled driver abandons live work and releases its claims", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	ALB.bots.available = function() return { bot("A", 0) } end
	ALB.interaction:tick(0)
	T.truthy(ALB.blackboard:is_claimed("t1"))
	ALB.settings.interaction_fsm = false
	ALB.interaction:tick(0.4)
	T.falsy(ALB.blackboard:is_claimed("t1"))
	T.eq(ALB.interaction:active_count(), 0)
end)

T.test("a bot that cannot interact is never assigned", function()
	local ALB = load()
	definition(ALB, { x = 100, can_interact = false })
	ALB.bots.available = function() return { bot("A", 100) } end
	ALB.interaction:tick(0)
	T.eq(ALB.interaction:active_count(), 0)
end)

T.test("a throwing discover costs that definition, not the scan", function()
	local ALB = load()
	definition(ALB, { id = "good", x = 100 })
	ALB.interaction:register_definition({
		id = "bad", discover = function() error("boom") end,
		interaction_pos = function() end, exists = function() return true end,
		still_needed = function() return true end, can_interact = function() return true end,
		begin = function() return true end, interaction_done = function() return true end,
	})
	ALB.bots.available = function() return { bot("A", 100) } end
	local ok = pcall(function() ALB.interaction:tick(0) end)
	T.truthy(ok)
	T.eq(ALB.interaction:active_count(), 1, "the healthy definition still ran")
end)

T.test("status reports live instances as plain strings and numbers", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	ALB.bots.available = function() return { bot("A", 0) } end
	ALB.interaction:tick(0)
	local rows = ALB.interaction:status(1)
	T.eq(#rows, 1)
	T.eq(rows[1].definition, "test_def")
	T.eq(type(rows[1].owner), "string", "a dump that crashes on userdata is unreadable")
	T.eq(type(rows[1].state), "string")
end)

T.test("on_stop clears instances, cooldowns and telemetry", function()
	local ALB = load()
	definition(ALB, { x = 9000 })
	ALB.bots.available = function() return { bot("A", 0) } end
	ALB.interaction:tick(0)
	ALB.interaction:on_stop()
	T.eq(ALB.interaction:active_count(), 0)
	T.eq(next(ALB.interaction:telemetry()), nil)
end)

T.test("eligible ranks bots by distance and never orders engine keys", function()
	local ALB = load()
	local _, target, def = definition(ALB, { x = 0 })
	local far, near = bot("far", 5000), bot("near", 100)
	local ok, ranked = pcall(function()
		return ALB.interaction.eligible({ far, near }, target, def, P(0))
	end)
	T.truthy(ok, "eligible ordered raw engine keys: " .. tostring(ranked))
	T.eq(ranked[1], near)
end)

T.test("the interaction driver registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "interaction" then found = true end
	end
	T.truthy(found)
end)
