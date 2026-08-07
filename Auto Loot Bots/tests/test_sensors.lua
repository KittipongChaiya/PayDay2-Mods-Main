-- Auto Loot Bots :: regression tests for game-facing world sensors
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("config.lua")
	mock.load("core/blackboard.lua")
	mock.load("sensors.lua")
	return _G.AutoLootBots
end

-- A bot that passes every availability check, so a test can isolate the one
-- exclusion it is actually about.
local function idle_bot(name)
	local key = mock.opaque_key(name)
	local movement = { carrying_bag = function() return false end }
	return {
		_alive = true,
		key = function() return key end,
		movement = function() return movement end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			objective = function() return nil end,
		} end,
		character_damage = function() return { need_revive = function() return false end,
			dead = function() return false end } end,
	}
end

local function bot_with_carry(carry_unit, carrying)
	local movement = { _carry_unit = carry_unit }
	function movement:carrying_bag() return carrying end
	return {
		_alive = true,
		movement = function() return movement end,
	}
end

T.test("carried_bag resolves the unit behind CopMovement's boolean carry status", function()
	local ALB = load()
	local bag = { _alive = true }
	local bot = bot_with_carry(bag, true)
	T.truthy(ALB.bots.is_carrying(bot))
	T.eq(ALB.bots.carried_bag(bot), bag)
end)

T.test("carried_bag returns nil for an empty carry state without probing a boolean", function()
	local ALB = load()
	local bot = bot_with_carry(nil, false)
	T.falsy(ALB.bots.is_carrying(bot))
	T.eq(ALB.bots.carried_bag(bot), nil)
end)

T.test("job reconciliation keeps a delivery whose bot carries the assigned bag", function()
	local ALB = load()
	ALB.nav = {}
	mock.load("jobs.lua")
	local bag = {
		_alive = true,
		carry_data = function()
			return { value = function() return 100 end }
		end,
	}
	local bot = bot_with_carry(bag, true)
	local job = { bot_unit = bot, bot_key = "A", bag_unit = bag, bag_key = "bag", phase = "deliver" }
	ALB.jobs.by_bot = { A = job }
	ALB.assignment:reserve("bag", "A")
	ALB.jobs:reconcile()
	T.eq(ALB.jobs.by_bot.A, job)
	T.eq(ALB.assignment:reserver_of("bag"), "A")
end)

--============================================================================
-- a blackboard claim means busy
--============================================================================
-- The interaction driver claims a target on assignment and only issues the move
-- objective on the NEXT tick. Without this, the loot scheduler sees a bot with
-- no alb_task objective in that window and hands it a bag -- so the bot is
-- reserved for a drill and carrying loot at the same time, and one of the two
-- jobs is silently abandoned.
--
-- A lookup only. Claim keys are engine userdata and must never be sorted.

T.test("a bot holding a blackboard claim cannot take a new loot job", function()
	local ALB = load()
	local b = idle_bot("A")
	T.truthy(ALB.bots.can_take_new_job(b), "healthy baseline")
	ALB.blackboard:claim("drill1", b:key(), { intent = "drill_repair", since = 0 })
	T.falsy(ALB.bots.can_take_new_job(b), "a reservation IS a commitment")
end)

T.test("releasing the claim makes the bot available again", function()
	local ALB = load()
	local b = idle_bot("A")
	ALB.blackboard:claim("drill1", b:key())
	ALB.blackboard:release("drill1")
	T.truthy(ALB.bots.can_take_new_job(b))
end)

T.test("another bot's claim does not block this one", function()
	local ALB = load()
	local a, b = idle_bot("A"), idle_bot("B")
	ALB.blackboard:claim("drill1", a:key())
	T.truthy(ALB.bots.can_take_new_job(b))
end)

T.test("availability survives a missing blackboard", function()
	local ALB = load()
	local b = idle_bot("A")
	ALB.blackboard = nil
	T.truthy(ALB.bots.can_take_new_job(b))
end)

T.test("the claim check works with opaque engine keys", function()
	local ALB = load()
	local b = idle_bot("A")
	local ok = pcall(function() return ALB.bots.can_take_new_job(b) end)
	T.truthy(ok, "claim keys must never be ordered")
end)
