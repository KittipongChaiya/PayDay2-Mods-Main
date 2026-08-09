-- tactics/cadence.lua -- the S2 adapter: when a bot re-evaluates its position.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(open)
	mock.install_engine({
		groupai = { whisper_mode = not open, enemy_weapons_hot = open and true or false },
	})
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("core/profiles.lua")
	ns.budget = mock.load("core/budget.lua")
	ns.blackboard = mock.load("core/blackboard.lua")
	ns.gate = mock.load("gate.lua")
	ns.patch = mock.load("patch/apply.lua")
	mock.load("world/geometry.lua")
	local Cad = mock.load("tactics/cadence.lua")
	ns.gate:evaluate(0)
	ns.patch:install()
	return Cad, ns, _G.TeamAILogicAssault._upd_enemy_detection
end

local function bot_data(t, cover_chk_t)
	local unit = mock.unit({ name = "bot1" })
	local data = mock.logic_data({ unit = unit, t = t })
	data.internal_data = { cover_chk_t = cover_chk_t }
	return data, unit
end

T.test("the original is always called, with its arguments", function()
	local Cad, ns, fn = fresh(true)
	local data = bot_data(10, 12)
	mock.clear_calls()
	fn(data, true)
	local call = mock.called("TeamAILogicAssault._upd_enemy_detection")
	T.truthy(call)
	T.eq(call.args[2], true, "the synchronous flag must survive")
end)

T.test("with the gate shut nothing is touched", function()
	local Cad, ns, fn = fresh(false)
	local data, unit = bot_data(10, 12)
	ns.blackboard:set_advice(unit:key(), { focus_key = "x" }, 10, 5)
	fn(data)
	T.eq(data.internal_data.cover_chk_t, 12)
end)

T.test("with no advice nothing is touched", function()
	local Cad, ns, fn = fresh(true)
	local data = bot_data(10, 12)
	fn(data)
	T.eq(data.internal_data.cover_chk_t, 12)
end)

T.test("a new focus brings the cover re-check forward", function()
	local Cad, ns, fn = fresh(true)
	local data, unit = bot_data(10, 12)
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	fn(data)
	T.truthy(data.internal_data.cover_chk_t < 12,
		"having decided the Bulldozer matters, the bot should reposition for it now")
end)

T.test("the re-check is never brought closer than the minimum interval", function()
	local Cad, ns, fn = fresh(true)
	local data, unit = bot_data(10, 12)
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	fn(data)
	T.truthy(data.internal_data.cover_chk_t >= 10 + Cad.MIN_COVER_INTERVAL,
		"re-pathing every frame is a stutter, not a tactic")
end)

T.test("an unchanged focus does not keep resetting the timer", function()
	local Cad, ns, fn = fresh(true)
	local data, unit = bot_data(10, 12)
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	fn(data)
	local after_first = data.internal_data.cover_chk_t
	data.t = 10.1
	fn(data)
	T.eq(data.internal_data.cover_chk_t, after_first, "the same order twice is not a new order")
end)

T.test("the timer is only ever brought forward, never pushed back", function()
	local Cad, ns, fn = fresh(true)
	local data, unit = bot_data(10, 10.05)
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	fn(data)
	T.truthy(data.internal_data.cover_chk_t <= 10.05,
		"delaying a check the engine already wanted would make bots slower, not faster")
end)

T.test("switching positioning off disables the adapter", function()
	local Cad, ns, fn = fresh(true)
	ns.config:set("positioning", false)
	local data, unit = bot_data(10, 12)
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	fn(data)
	T.eq(data.internal_data.cover_chk_t, 12)
end)

T.test("a bot whose logic has no internal data yet does not raise", function()
	local Cad, ns, fn = fresh(true)
	local unit = mock.unit({ name = "bot1" })
	local data = mock.logic_data({ unit = unit, t = 10 })
	data.internal_data = nil
	ns.blackboard:set_advice(unit:key(), { focus_key = "dozer" }, 10, 5)
	T.truthy(pcall(fn, data))
end)

T.test("a bot with no unit does not raise", function()
	local Cad, ns, fn = fresh(true)
	local data = mock.logic_data({ t = 10 })
	data.unit = nil
	T.truthy(pcall(fn, data))
end)
