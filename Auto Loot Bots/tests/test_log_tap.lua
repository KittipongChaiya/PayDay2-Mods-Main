-- Auto Loot Bots :: unit tests for the automatic instrumentation taps
--
-- The taps are the cheapest instrumentation in the mod: rather than editing a
-- hundred call sites, they wrap the four places every subsystem already funnels
-- through -- the event bus, the manager registry, the task registry, and the
-- guarded-call helper. One wrap covers everything downstream of it.
--
-- Because they wrap live functions, the tests here are mostly about what a tap
-- must NOT do: change a return value, wrap twice, survive a detach, or keep
-- costing anything once logging is off.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")
mock.load("logging/context.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("core/blackboard.lua")
mock.load("tasks/task.lua")
mock.load("sensors.lua")
mock.load("logging/tap.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local TAP = ALB.log_tap

local function configure(level)
	ALB.settings = ALB.settings or {}
	ALB.settings.log_level = level
	ALB.settings.log_subsystems = ""
	ALB.settings.log_ring = true
	ALB.settings.log_ring_size = 64
	L:configure()
	ALB.log_sinks:reconfigure()
	TAP:reconfigure()
end

local function records()
	return ALB.log_sinks:tail(64)
end

local function find(pattern, sub)
	for _, r in ipairs(records()) do
		if (not sub or r.sub == sub) and tostring(r.msg):find(pattern, 1, true) then return r end
	end
	return nil
end

--== attach / detach symmetry ================================================

T.test("attaching a tap preserves the event bus return value", function()
	configure(L.TRACE)
	ALB.events:clear_all()
	ALB.events:subscribe("thing", "a", function() end)
	ALB.events:subscribe("thing", "b", function() end)
	T.eq(ALB.events:emit("thing", {}), 2, "emit must still report how many handlers ran")
end)

T.test("detaching restores the original functions exactly", function()
	configure(L.TRACE)
	local wrapped = ALB.events.emit
	TAP:detach()
	T.truthy(ALB.events.emit ~= wrapped, "emit should have been restored")
	local restored = ALB.events.emit
	TAP:detach()
	T.eq(ALB.events.emit, restored, "a second detach must be a no-op")
	configure(L.TRACE)
end)

T.test("attaching twice does not stack wrappers", function()
	configure(L.TRACE)
	local once = ALB.events.emit
	TAP:attach()
	T.eq(ALB.events.emit, once, "a second attach must not re-wrap")
end)

T.test("the tap detaches itself entirely when logging is off", function()
	configure(L.OFF)
	T.falsy(TAP:attached(), "no tap should remain attached in production mode")
	configure(L.TRACE)
	T.truthy(TAP:attached())
end)

T.test("the tap stays detached below its own threshold", function()
	-- Event dispatch is TRACE-level detail; wrapping the bus to then discard every
	-- record would be pure overhead.
	configure(L.INFO)
	T.falsy(TAP:attached(), "the tap should not wrap anything at INFO")
	configure(L.TRACE)
end)

--== event bus tap ===========================================================

T.test("emitting an event is logged with its name and handler count", function()
	configure(L.TRACE)
	ALB.events:clear_all()
	ALB.events:subscribe("alarm_state_changed", "x", function() end)
	ALB.events:emit("alarm_state_changed", { loud = true })
	T.truthy(find("alarm_state_changed", "events"), "no record for the emitted event")
end)

T.test("an event with no subscribers is not logged as dispatch noise", function()
	configure(L.TRACE)
	ALB.events:clear_all()
	ALB.log_sinks:ring_reset(64)
	ALB.events:emit("nobody_listening", {})
	T.falsy(find("nobody_listening", "events"), "a no-op emit should not produce a record")
end)

T.test("queueing and pumping are logged", function()
	configure(L.TRACE)
	ALB.events:clear_all()
	ALB.events:subscribe("queued_thing", "x", function() end)
	ALB.events:queue("queued_thing", {})
	ALB.events:pump()
	T.truthy(find("queued_thing", "events"), "no record for the queued event")
end)

T.test("a subscriber that throws is reported at WARN, not swallowed silently", function()
	configure(L.TRACE)
	ALB.events:clear_all()
	ALB.events:subscribe("boom", "bad", function() error("handler blew up") end)
	ALB.events:emit("boom", {})
	local r = find("bad", "events")
	T.truthy(r, "a failing handler must produce a record")
	T.truthy(r.lvl <= L.WARN, "a failing handler is a warning, not trace detail")
end)

--== registry tap ============================================================

T.test("a manager whose tick throws is reported with its name", function()
	configure(L.TRACE)
	ALB.registry:clear()
	local m = ALB.Manager.new("exploding")
	m.tick = function() error("manager failure") end
	ALB.registry:register(m)
	ALB.registry:tick(1, 0.1)
	local r = find("exploding", "registry")
	T.truthy(r, "a throwing manager must be reported")
	T.truthy(r.lvl <= L.WARN)
end)

T.test("a healthy manager tick produces no warning", function()
	configure(L.TRACE)
	ALB.registry:clear()
	ALB.log_sinks:ring_reset(64)
	local m = ALB.Manager.new("healthy")
	m.tick = function() end
	ALB.registry:register(m)
	ALB.registry:tick(1, 0.1)
	for _, r in ipairs(records()) do
		T.truthy(r.lvl > L.WARN or r.sub ~= "registry",
			"a healthy tick should not warn: " .. tostring(r.msg))
	end
end)

--== task registry tap =======================================================

T.test("starting a task instance is logged with its id and type", function()
	configure(L.TRACE)
	ALB.tasks:clear()
	local desc = {
		id = "drill_repair", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
	}
	ALB.tasks:register_type(desc)
	local bot = { _alive = true, key = function() return "b1" end }
	local inst = ALB.tasks:start(bot, { type = "drill_repair", _type = desc, resource = "d1" }, 0)
	local r = find("drill_repair", "tasks")
	T.truthy(r, "starting a task must be logged")
	T.eq(r.task, inst.id, "the record must carry the instance id")
end)

T.test("a task instance ending is logged with the reason it ended", function()
	configure(L.TRACE)
	ALB.tasks:clear()
	local desc = {
		id = "ecm_deploy", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
		is_done = function() return true end,
	}
	ALB.tasks:register_type(desc)
	local bot = { _alive = true, key = function() return "b1" end }
	ALB.tasks:start(bot, { type = "ecm_deploy", _type = desc, resource = "e1" }, 0)
	ALB.log_sinks:ring_reset(64)
	ALB.tasks:reconcile(1, {})
	T.truthy(find("done", "tasks"), "the end reason must be logged")
end)

T.test("a task that times out is reported at WARN", function()
	configure(L.TRACE)
	ALB.tasks:clear()
	ALB.C = ALB.C or {}
	ALB.C.task_timeout = 5
	local desc = {
		id = "slow", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
	}
	ALB.tasks:register_type(desc)
	local bot = { _alive = true, key = function() return "b1" end }
	ALB.tasks:start(bot, { type = "slow", _type = desc, resource = "s1" }, 0)
	ALB.log_sinks:ring_reset(64)
	ALB.tasks:reconcile(100, {})
	local r = find("timeout", "tasks")
	T.truthy(r, "a timeout must be logged")
	T.truthy(r.lvl <= L.WARN, "a timeout is a warning, not trace detail")
end)

--== guarded-call tap ========================================================

T.test("a failure inside util.try is reported with its context label", function()
	configure(L.TRACE)
	ALB.log_sinks:ring_reset(64)
	ALB.util.try(function() error("inner explosion") end, "set pickup objective")
	local r = find("set pickup objective")
	T.truthy(r, "the guarded context must appear in the record")
	T.truthy(tostring(r.msg):find("inner explosion", 1, true), "the error text must be preserved")
end)

T.test("util.try still returns the function result when it succeeds", function()
	configure(L.TRACE)
	T.eq(ALB.util.try(function() return 99 end, "fine"), 99)
end)

T.test("util.try still returns nil when the function fails", function()
	configure(L.TRACE)
	T.eq(ALB.util.try(function() error("x") end, "broken"), nil)
end)

--== production mode =========================================================

T.test("with logging off the event bus is the untouched original", function()
	configure(L.TRACE)
	local tapped = ALB.events.emit
	configure(L.OFF)
	T.truthy(ALB.events.emit ~= tapped, "the bus must be unwrapped in production mode")
	ALB.events:clear_all()
	ALB.events:subscribe("still_works", "k", function() end)
	T.eq(ALB.events:emit("still_works", {}), 1, "the bus must still work untapped")
end)

T.test("util.try keeps working with logging fully off", function()
	configure(L.OFF)
	T.eq(ALB.util.try(function() return 7 end, "ctx"), 7)
	T.eq(ALB.util.try(function() error("nope") end, "ctx"), nil)
	configure(L.TRACE)
end)
