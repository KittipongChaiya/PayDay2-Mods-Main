-- Auto Loot Bots :: unit tests for the ambient log context (logging/context.lua)
--
-- The context provider is what lets a call site write
--     L:debug(SUB.nav, { bot = key }, "stuck")
-- and still get frame, tick, mission state and wall clock on the record. It is
-- read once per scan and cached, because resolving mission state per record would
-- turn a cheap log call into a manager query.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")
mock.load("logging/context.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger
local C = ALB.log_context

ALB.settings = ALB.settings or {}
ALB.settings.log_level = L.TRACE
ALB.settings.log_subsystems = ""
ALB.settings.log_ring = true
ALB.settings.log_ring_size = 32
L:configure()
ALB.log_sinks:reconfigure()

local function last()
	local t = ALB.log_sinks:tail(1)
	return t[1]
end

--== frame and tick counters =================================================

T.test("the frame counter starts at zero and advances on every frame", function()
	C:reset()
	T.eq(C:frame(), 0)
	C:on_frame()
	C:on_frame()
	T.eq(C:frame(), 2)
end)

T.test("the tick counter advances independently of the frame counter", function()
	C:reset()
	C:on_frame()
	C:on_frame()
	C:on_tick()
	T.eq(C:frame(), 2)
	T.eq(C:tick(), 1)
end)

T.test("counters survive a heist ending so log ordering stays monotonic", function()
	-- Resetting to zero mid-session would make two records claim the same frame,
	-- which breaks any tool that sorts a log by frame.
	C:reset()
	C:on_frame()
	local before = C:frame()
	C:on_heist_end()
	C:on_frame()
	T.truthy(C:frame() > before, "frame counter must not rewind between heists")
end)

T.test("the frame counter is what lands on a record", function()
	C:reset()
	for _ = 1, 5 do C:on_frame() end
	C:on_tick()
	L:info(L.SUB.nav, nil, "x")
	T.eq(last().frame, 5)
	T.eq(last().tick, 1)
end)

--== mission state ===========================================================

T.test("mission state reports unknown before a heist is running", function()
	C:reset()
	_G.managers = {}
	C:refresh()
	T.eq(C:mission(), "-")
end)

T.test("mission state reports stealth while whisper mode is on", function()
	C:reset()
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return true end }
	end } }
	C:refresh()
	T.truthy(C:mission():find("stealth", 1, true), "got: " .. C:mission())
end)

T.test("mission state reports loud once the alarm is raised", function()
	C:reset()
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return false end }
	end } }
	C:refresh()
	T.truthy(C:mission():find("loud", 1, true), "got: " .. C:mission())
end)

T.test("mission state includes the escape state when mission analysis knows it", function()
	C:reset()
	_G.managers = { groupai = { state = function()
		return { whisper_mode = function() return false end }
	end } }
	ALB.mission_analysis = { escape_state = function() return "escape_open" end }
	C:refresh()
	T.truthy(C:mission():find("escape_open", 1, true), "got: " .. C:mission())
	ALB.mission_analysis = nil
end)

T.test("a throwing mission source degrades to unknown instead of breaking the log", function()
	C:reset()
	_G.managers = { groupai = { state = function() error("engine exploded") end } }
	C:refresh()
	T.eq(C:mission(), "-")
	_G.managers = {}
end)

T.test("mission state is resolved on refresh, not on every record", function()
	C:reset()
	local calls = 0
	_G.managers = { groupai = { state = function()
		calls = calls + 1
		return { whisper_mode = function() return true end }
	end } }
	C:refresh()
	local after_refresh = calls
	L:info(L.SUB.nav, nil, "a")
	L:info(L.SUB.nav, nil, "b")
	L:info(L.SUB.nav, nil, "c")
	T.eq(calls, after_refresh, "records must reuse the cached mission state")
	_G.managers = {}
end)

--== ambient snapshot ========================================================

T.test("ambient supplies the fields the core cannot compute for itself", function()
	C:reset()
	C:on_frame()
	C:on_tick()
	local a = C:ambient()
	for _, f in ipairs({ "ts", "game_t", "frame", "tick", "mission" }) do
		T.truthy(a[f] ~= nil, "ambient is missing " .. f)
	end
end)

T.test("ambient game_t tracks the engine clock", function()
	C:reset()
	mock.set_time(42.5)
	C:refresh()
	T.eq(C:ambient().game_t, 42.5)
end)

--== bot identity ===========================================================

T.test("describe_bot yields a stable short identifier", function()
	local bot = { _alive = true, key = function() return "unit_77" end }
	T.eq(C.describe_bot(bot), "unit_77")
end)

T.test("describe_bot prefers a readable character name when one is available", function()
	local bot = {
		_alive = true,
		key = function() return "unit_77" end,
		base = function() return { _tweak_table = "dallas" } end,
	}
	T.truthy(C.describe_bot(bot):find("dallas", 1, true), "got: " .. C.describe_bot(bot))
end)

T.test("describe_bot never throws on a dead or malformed unit", function()
	T.eq(C.describe_bot(nil), "-")
	T.eq(C.describe_bot({ _alive = false }), "-")
	T.eq(C.describe_bot({ _alive = true }), "-")
end)

T.test("describe_bot stores no reference to the unit itself", function()
	-- The flight recorder retains records for the whole session; holding a unit
	-- handle would keep dead units alive and leak across heists.
	local bot = { _alive = true, key = function() return "unit_5" end }
	T.eq(type(C.describe_bot(bot)), "string")
end)

--== ai state ================================================================

T.test("describe_ai_state reports the bot's objective type and our own phase", function()
	local bot = {
		_alive = true,
		brain = function() return { objective = function()
			return { type = "follow", alb_phase = "pickup" }
		end } end,
	}
	local s = C.describe_ai_state(bot)
	T.truthy(s:find("follow", 1, true), "got: " .. s)
	T.truthy(s:find("pickup", 1, true), "got: " .. s)
end)

T.test("describe_ai_state reports idle when the bot has no objective", function()
	local bot = { _alive = true, brain = function() return { objective = function() return nil end } end }
	T.eq(C.describe_ai_state(bot), "idle")
end)

T.test("describe_ai_state never throws on a brainless unit", function()
	T.eq(C.describe_ai_state(nil), "-")
	T.eq(C.describe_ai_state({ _alive = true }), "-")
end)

--== the `for_bot` convenience ===============================================

T.test("for_bot builds a ready-made context table for a call site", function()
	local bot = { _alive = true, key = function() return "unit_9" end }
	local ctx = C.for_bot(bot, { task = 12, bag = "bag4" })
	T.eq(ctx.bot, "unit_9")
	T.eq(ctx.task, 12)
	T.eq(ctx.bag, "bag4")
	T.truthy(ctx.ai_state ~= nil)
end)

T.test("for_bot lands its fields on the emitted record", function()
	C:reset()
	local bot = { _alive = true, key = function() return "unit_3" end }
	L:info(L.SUB.jobs, C.for_bot(bot, { bag = "bag1" }), "picked up")
	local r = last()
	T.eq(r.bot, "unit_3")
	T.eq(r.bag, "bag1")
	T.eq(r.msg, "picked up")
end)

--== stable identifiers ======================================================
-- A record's `task` field is only useful if the same unit of work keeps the same
-- id from assignment to completion. Neither loot jobs nor coordinator task
-- instances had an identity before -- jobs were keyed by bot, instances by
-- resource, and both of those change hands.

mock.load("core/blackboard.lua")
mock.load("tasks/task.lua")

T.test("task instance ids are unique and strictly increasing", function()
	local TK = ALB.tasks
	TK:clear()
	local seen, last_id = {}, 0
	local desc = {
		id = "t", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
	}
	TK:register_type(desc)
	for i = 1, 5 do
		local bot = { _alive = true, key = function() return "b" .. i end }
		local inst = TK:start(bot, { type = "t", _type = desc, resource = "res" .. i }, 0)
		T.truthy(inst, "instance " .. i .. " should have started")
		T.truthy(inst.id, "instance " .. i .. " has no id")
		T.falsy(seen[inst.id], "duplicate task instance id: " .. tostring(inst.id))
		T.truthy(inst.id > last_id, "task instance ids must increase")
		seen[inst.id] = true
		last_id = inst.id
	end
end)

T.test("a task instance keeps its id for its whole lifetime", function()
	local TK = ALB.tasks
	TK:clear()
	local desc = {
		id = "t2", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
		is_done = function() return true end,
	}
	TK:register_type(desc)
	local bot = { _alive = true, key = function() return "b1" end }
	local inst = TK:start(bot, { type = "t2", _type = desc, resource = "r1" }, 0)
	local id = inst.id
	T.truthy(id, "the instance must have an id to begin with")
	TK:reconcile(1, {})
	T.eq(inst.id, id, "the id must not change as the instance progresses")
end)

T.test("a one-shot (resource-less) task still reports an id", function()
	local TK = ALB.tasks
	TK:clear()
	local desc = {
		id = "t3", candidates = function() return {} end,
		cost = function() return 1 end, execute = function() return true end,
	}
	TK:register_type(desc)
	local bot = { _alive = true, key = function() return "b1" end }
	local marker = TK:start(bot, { type = "t3", _type = desc }, 0)
	T.truthy(marker and marker.id, "a one-shot task should still be identifiable")
end)

T.test("loot jobs draw from their own monotonic id sequence", function()
	mock.load("jobs.lua")
	local J = ALB.jobs
	local a, b, c = J:_next_id(), J:_next_id(), J:_next_id()
	T.truthy(b > a and c > b, "job ids must strictly increase")
end)

--== controller wiring =======================================================
-- The counters are only meaningful if the controller actually drives them, and
-- the frame counter specifically must advance even while the mod is inactive --
-- otherwise every record logged during a menu or a failed host check claims the
-- same frame.

mock.load("sensors.lua")
mock.load("nav.lua")
mock.load("diagnostics.lua")
mock.load("controller.lua")

T.test("the controller advances the frame counter even when it is not running", function()
	local ctrl = ALB.controller
	C:reset()
	local restore = ctrl.should_run
	ctrl.should_run = function() return false end
	ctrl:update(1.0, 0.016)
	ctrl:update(1.016, 0.016)
	ctrl.should_run = restore
	T.eq(C:frame(), 2, "frames must be counted regardless of whether the mod is active")
end)

T.test("the controller does not advance the tick counter while inactive", function()
	local ctrl = ALB.controller
	C:reset()
	local restore = ctrl.should_run
	ctrl.should_run = function() return false end
	ctrl:update(1.0, 0.016)
	ctrl.should_run = restore
	T.eq(C:tick(), 0, "a scan tick only happens when the mod is actually scanning")
end)
