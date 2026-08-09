-- tactics/cover.lua -- the S3 adapter: CopLogicAttack._chk_wants_to_take_cover.
--
-- This is the one seam the mod patches that the POLICE also run. The guard that
-- keeps it off enemy AI is the most safety-critical line in the codebase: a leak
-- here would mean the mod silently improves the cops, which is the opposite of
-- what it is for.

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
	local Cover = mock.load("tactics/cover.lua")
	ns.gate:evaluate(0)
	ns.patch:install()
	return Cover, ns, _G.CopLogicAttack._chk_wants_to_take_cover
end

-- A bot: its logic table is one of TeamAIBrain's.
local function team_data(bias, ns)
	local unit = mock.unit({ name = "bot1" })
	local data = mock.logic_data({ unit = unit, t = 10, logic = _G.TeamAILogicAssault })
	if bias then ns.blackboard:set_advice(unit:key(), { cover_bias = bias }, 10, 5) end
	return data, unit
end

-- A police unit: same function, different logic table.
local function cop_data(ns)
	local unit = mock.unit({ name = "cop1" })
	local data = mock.logic_data({ unit = unit, t = 10, logic = _G.CopLogicAttack })
	ns.blackboard:set_advice(unit:key(), { cover_bias = 1 }, 10, 5)
	return data, unit
end

T.test("a police unit is passed straight through", function()
	local Cover, ns, fn = fresh(true)
	local data = cop_data(ns)
	-- Even with maximal advice sitting on its key, a cop must get vanilla's answer.
	T.eq(fn(data, data.internal_data), false,
		"this mod changes the crew, never the enemy")
end)

T.test("a unit whose logic is not a team-AI logic is passed through", function()
	local Cover, ns, fn = fresh(true)
	local unit = mock.unit({ name = "joker" })
	-- A converted enemy runs cop logic and must stay untouched.
	local data = mock.logic_data({ unit = unit, t = 10, logic = _G.CopLogicIdle })
	ns.blackboard:set_advice(unit:key(), { cover_bias = 1 }, 10, 5)
	T.eq(fn(data, data.internal_data), false)
end)

T.test("the original is always called", function()
	local Cover, ns, fn = fresh(true)
	local data = team_data(1, ns)
	mock.clear_calls()
	fn(data, data.internal_data)
	T.eq(mock.call_count("CopLogicAttack._chk_wants_to_take_cover"), 1)
end)

T.test("a badly hurt bot takes cover when vanilla would not", function()
	local Cover, ns, fn = fresh(true)
	local data = team_data(1, ns)
	T.eq(fn(data, data.internal_data), true,
		"the whole survival behaviour of this mod is expressed here")
end)

T.test("a healthy bot is left to vanilla's judgement", function()
	local Cover, ns, fn = fresh(true)
	local data = team_data(0.1, ns)
	T.eq(fn(data, data.internal_data), false)
end)

T.test("the adapter never talks a bot OUT of cover", function()
	local Cover, ns, fn = fresh(true)
	-- Vanilla says take cover; no advice may reverse that.
	_G.CopLogicAttack._chk_wants_to_take_cover = function() return true end
	ns.patch:reset()
	mock.load("tactics/cover.lua")
	ns.patch:install()
	local data = team_data(0, ns)
	T.eq(_G.CopLogicAttack._chk_wants_to_take_cover(data, data.internal_data), true,
		"making a bot less safe than vanilla is a nerf, not a feature")
end)

T.test("with the gate shut the vanilla answer stands", function()
	local Cover, ns, fn = fresh(false)
	local data = team_data(1, ns)
	T.eq(fn(data, data.internal_data), false)
end)

T.test("with no advice the vanilla answer stands", function()
	local Cover, ns, fn = fresh(true)
	local data = team_data(nil, ns)
	T.eq(fn(data, data.internal_data), false)
end)

T.test("switching cover off disables the adapter", function()
	local Cover, ns, fn = fresh(true)
	ns.config:set("cover", false)
	local data = team_data(1, ns)
	T.eq(fn(data, data.internal_data), false)
end)

T.test("a data blob with no logic at all is passed through", function()
	local Cover, ns, fn = fresh(true)
	local unit = mock.unit({ name = "mystery" })
	local data = mock.logic_data({ unit = unit, t = 10 })
	data.logic = nil
	ns.blackboard:set_advice(unit:key(), { cover_bias = 1 }, 10, 5)
	T.eq(fn(data, data.internal_data), false, "if we cannot prove it is a bot, we do nothing")
end)

T.test("no TeamAIBrain in the environment means no bots and no changes", function()
	local Cover, ns, fn = fresh(true)
	local data = team_data(1, ns)
	_G.TeamAIBrain = nil
	T.eq(fn(data, data.internal_data), false, "without a way to identify a bot we stay out")
end)
