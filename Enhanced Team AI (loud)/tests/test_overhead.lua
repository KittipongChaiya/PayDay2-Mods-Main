-- The hot path. TeamAILogicIdle._get_priority_attention runs several times a
-- second for every bot from four logic states, so what this wrapper costs when
-- the mod has nothing to say is the mod's real performance profile.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(open)
	mock.install_engine({
		groupai = { whisper_mode = not open, enemy_weapons_hot = open and true or false },
	})
	local ns = mock.fresh()
	for _, m in ipairs({
		"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
		"core/profiles.lua", "core/budget.lua", "core/blackboard.lua",
		"gate.lua", "patch/apply.lua", "world/geometry.lua",
		"tactics/priority.lua", "tactics/cadence.lua", "tactics/cover.lua",
	}) do mock.load(m) end
	ns.gate:evaluate(0)
	ns.patch:install()
	return ns
end

local function scene()
	local cop = mock.attention({ name = "cop1" })
	local unit = mock.unit({ name = "bot1" })
	local data = mock.logic_data({ unit = unit, vanilla_pick = cop, t = 0 })
	return data, { [cop.u_key] = cop }, unit, cop
end

-- Bytes of Lua heap consumed by `iterations` calls of fn.
local function heap_growth(fn, iterations)
	collectgarbage("collect")
	local before = collectgarbage("count")
	for _ = 1, iterations do fn() end
	local after = collectgarbage("count")
	collectgarbage("collect")
	return (after - before) * 1024
end

T.test("the gated wrapper survives a heist's worth of calls", function()
	local ns = fresh(false)
	local fn = _G.TeamAILogicIdle._get_priority_attention
	local data, objects = scene()
	-- Four bots, four logic states, ten calls a second, thirty minutes.
	for _ = 1, 20000 do fn(data, objects) end
	T.eq(ns.blackboard:count(), 0, "and still has nothing to say")
end)

T.test("the gated wrapper does not accumulate heap", function()
	local ns = fresh(false)
	local fn = _G.TeamAILogicIdle._get_priority_attention
	local data, objects = scene()
	local per_call = heap_growth(function() fn(data, objects) end, 5000) / 5000
	-- Some garbage per call is unavoidable: the containment layer packs varargs.
	-- What matters is that it is small and constant, not that it is zero.
	T.truthy(per_call < 512, string.format("%.0f bytes per gated call is too much", per_call))
end)

T.test("the active wrapper does not accumulate heap either", function()
	local ns = fresh(true)
	local fn = _G.TeamAILogicIdle._get_priority_attention
	local data, objects, unit, cop = scene()
	ns.blackboard:set_advice(unit:key(), { focus_key = cop.u_key }, 0, 1e9)
	local per_call = heap_growth(function() fn(data, objects) end, 5000) / 5000
	T.truthy(per_call < 512, string.format("%.0f bytes per active call is too much", per_call))
end)

T.test("wrapper cost does not grow with the number of enemies on the board", function()
	-- The wrapper must be a lookup, not a search. If it scanned the attention
	-- table, a forty-cop wave would cost forty times a quiet corridor.
	local ns = fresh(true)
	local fn = _G.TeamAILogicIdle._get_priority_attention
	local unit = mock.unit({ name = "bot1" })

	local function board(n)
		local objects, first = {}, nil
		for i = 1, n do
			local cop = mock.attention({ name = string.format("cop%03d", i) })
			objects[cop.u_key] = cop
			first = first or cop
		end
		local data = mock.logic_data({ unit = unit, vanilla_pick = first, t = 0 })
		ns.blackboard:set_advice(unit:key(), { focus_key = first.u_key }, 0, 1e9)
		return data, objects
	end

	local small_data, small = board(2)
	local large_data, large = board(80)

	local small_cost = heap_growth(function() fn(small_data, small) end, 3000)
	local large_cost = heap_growth(function() fn(large_data, large) end, 3000)

	-- Allow generous slack for allocator noise; a linear scan would be ~40x.
	T.truthy(large_cost < math.max(small_cost * 4, 1024 * 512),
		string.format("cost scaled with board size (%.0f vs %.0f bytes)", large_cost, small_cost))
end)

T.test("a controller tick with the gate shut is effectively free", function()
	local ns = fresh(false)
	mock.load("world/roster.lua")
	mock.load("world/threats.lua")
	mock.load("analysis/threat_score.lua")
	mock.load("analysis/target_matrix.lua")
	mock.load("command/focus_fire.lua")
	mock.load("command/roles.lua")
	mock.load("command/commander.lua")
	local Ctl = mock.load("controller.lua")

	for frame = 1, 5000 do Ctl:update(frame * 0.016, 0.016) end
	T.eq(Ctl:ticks(), 0, "a stealth heist never runs the thinking layer at all")
end)

T.test("the budget records every tick it is given", function()
	local ns = fresh(true)
	local B = ns.budget
	local now = 0
	B.now = function() return now end
	for _ = 1, B.WINDOW do
		B:begin_tick()
		now = now + 0.0005
		B:end_tick()
	end
	T.eq(B:report().samples, B.WINDOW)
	T.near(B:mean_ms(), 0.5, 1e-6)
end)
