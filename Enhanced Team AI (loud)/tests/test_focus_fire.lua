-- command/focus_fire.lua -- concentration and burst discipline.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	return mock.load("command/focus_fire.lua")
end

local function bot(key) return { key = key, pos = { x = 0, y = 0, z = 0 }, health = 1 } end

-- matrix entry list helper: pairs of {key, preference}
local function prefs(list)
	local out = {}
	for i, pair in ipairs(list) do out[i] = { key = pair[1], preference = pair[2] } end
	return out
end

T.test("with no concentration each bot shoots its own best target", function()
	local F = fresh()
	local matrix = {
		b1 = prefs({ { "x", 100 }, { "y", 90 } }),
		b2 = prefs({ { "y", 100 }, { "x", 90 } }),
	}
	local out = F.assign(matrix, { bot("b1"), bot("b2") }, { concentration = 0, t = 0 })
	T.eq(out.b1.key, "x")
	T.eq(out.b2.key, "y")
end)

T.test("with full concentration the crew converges on one target", function()
	local F = fresh()
	local matrix = {
		b1 = prefs({ { "x", 100 }, { "y", 90 } }),
		b2 = prefs({ { "y", 100 }, { "x", 90 } }),
	}
	local out = F.assign(matrix, { bot("b1"), bot("b2") }, { concentration = 1, crew_focus = "x", t = 0 })
	T.eq(out.b1.key, "x")
	T.eq(out.b2.key, "x", "focus fire is the point")
end)

T.test("concentration never drags a bot onto something it cannot reach", function()
	local F = fresh()
	-- The crew focus is not even in this bot's candidate list.
	local matrix = { b1 = prefs({ { "y", 100 } }) }
	local out = F.assign(matrix, { bot("b1") }, { concentration = 1, crew_focus = "x", t = 0 })
	T.eq(out.b1.key, "y")
end)

T.test("a bot keeps its target while the switch cooldown is running", function()
	local F = fresh()
	local previous = { b1 = { key = "x", switched_t = 10 } }
	local matrix = { b1 = prefs({ { "y", 105 }, { "x", 100 } }) }
	local out = F.assign(matrix, { bot("b1") }, { cooldown = 1, previous = previous, t = 10.5 })
	T.eq(out.b1.key, "x", "half-fired bursts thrown away is exactly what vanilla does wrong")
	T.eq(out.b1.switched_t, 10, "and the clock does not restart for standing still")
end)

T.test("the cooldown expires and the better target is taken", function()
	local F = fresh()
	local previous = { b1 = { key = "x", switched_t = 10 } }
	local matrix = { b1 = prefs({ { "y", 105 }, { "x", 100 } }) }
	local out = F.assign(matrix, { bot("b1") }, { cooldown = 1, previous = previous, t = 11.5 })
	T.eq(out.b1.key, "y")
	T.eq(out.b1.switched_t, 11.5, "the switch is stamped")
end)

T.test("a dramatically better target interrupts the cooldown", function()
	local F = fresh()
	-- A Bulldozer walking in must not have to wait out a burst timer.
	local previous = { b1 = { key = "x", switched_t = 10 } }
	local matrix = { b1 = prefs({ { "dozer", 300 }, { "x", 100 } }) }
	local out = F.assign(matrix, { bot("b1") }, { cooldown = 3, previous = previous, t = 10.1 })
	T.eq(out.b1.key, "dozer")
end)

T.test("a target that has gone is dropped immediately", function()
	local F = fresh()
	local previous = { b1 = { key = "dead_cop", switched_t = 10 } }
	local matrix = { b1 = prefs({ { "y", 50 } }) }
	local out = F.assign(matrix, { bot("b1") }, { cooldown = 5, previous = previous, t = 10.1 })
	T.eq(out.b1.key, "y", "the cooldown must not pin a bot to a corpse")
end)

T.test("a bot with nothing to shoot is given no target", function()
	local F = fresh()
	local out = F.assign({ b1 = {} }, { bot("b1") }, { t = 0 })
	T.eq(out.b1, nil, "no advice at all means the wrapper falls through to vanilla")
end)

T.test("the assignment is deterministic", function()
	local F = fresh()
	local matrix = {
		b1 = prefs({ { "x", 100 }, { "y", 100 } }),
		b2 = prefs({ { "y", 100 }, { "x", 100 } }),
	}
	local bots = { bot("b1"), bot("b2") }
	local function run()
		local out = F.assign(matrix, bots, { concentration = 0.5, crew_focus = "x", t = 0 })
		return (out.b1 and out.b1.key or "-") .. "," .. (out.b2 and out.b2.key or "-")
	end
	T.eq(run(), run())
end)

T.test("assigning does not mutate the previous assignment it was handed", function()
	local F = fresh()
	local previous = { b1 = { key = "x", switched_t = 10 } }
	F.assign({ b1 = prefs({ { "y", 999 } }) }, { bot("b1") }, { cooldown = 0, previous = previous, t = 20 })
	T.eq(previous.b1.key, "x")
	T.eq(previous.b1.switched_t, 10)
end)

T.test("a zero cooldown means every tick is free to re-pick", function()
	local F = fresh()
	local previous = { b1 = { key = "x", switched_t = 10 } }
	local out = F.assign({ b1 = prefs({ { "y", 101 }, { "x", 100 } }) },
		{ bot("b1") }, { cooldown = 0, previous = previous, t = 10.01 })
	T.eq(out.b1.key, "y")
end)
