-- command/commander.lua -- one plan for the whole crew, as a pure function.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	mock.load("analysis/threat_score.lua")
	mock.load("analysis/target_matrix.lua")
	mock.load("command/focus_fire.lua")
	local Roles = mock.load("command/roles.lua")
	return mock.load("command/commander.lua"), Roles
end

local function bot(key, o)
	o = o or {}
	return {
		key = key, pos = { x = o.x or 0, y = o.y or 0, z = 0 },
		health = o.health or 1, downed = o.downed or false,
	}
end

local function threat(key, x, o)
	o = o or {}
	local t = {
		key = key, pos = { x = x, y = 0, z = 0 }, dis = math.abs(x),
		verified = o.verified ~= false, is_special = o.is_special or false,
		is_shield = o.is_shield or false, seen_by = 1, reaction = 12,
	}
	for k, v in pairs(o) do if t[k] == nil then t[k] = v end end
	return t
end

local function world(bots, threats, players)
	return {
		roster = { bots = bots, players = players or {} },
		threats = { threats = threats },
		t = 100,
	}
end

T.test("a plan gives every live bot advice", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1"), bot("b2", { x = 300 }) }, { threat("t1", 800) }), {})
	T.truthy(plan.advice.b1)
	T.truthy(plan.advice.b2)
end)

T.test("no threats means no advice at all", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1") }, {}), {})
	T.eq(plan.advice.b1, nil, "with nothing to shoot the bots should just be vanilla bots")
end)

T.test("no bots means an empty plan rather than a crash", function()
	local C = fresh()
	local plan = C.plan(world({}, { threat("t1", 500) }), {})
	T.eq(next(plan.advice), nil)
end)

T.test("the crew focus is the most dangerous thing on the board", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1") }, {
		threat("cop", 200),
		threat("dozer", 1400, { is_special = true }),
	}), {})
	T.eq(plan.crew.focus_key, "dozer")
end)

T.test("with high concentration both bots are sent at the same target", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1", { x = 0 }), bot("b2", { x = 1500 }) }, {
		threat("near_b1", 100),
		threat("dozer", 1400, { is_special = true }),
	}), { concentration = 1 })
	T.eq(plan.advice.b1.focus_key, "dozer")
	T.eq(plan.advice.b2.focus_key, "dozer")
end)

T.test("a downed bot gets no firing advice", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1"), bot("down", { downed = true }) }, { threat("t1", 500) }), {})
	T.eq(plan.advice.down, nil)
end)

T.test("a hurt bot is advised to favour cover more than a healthy one", function()
	local C = fresh()
	local plan = C.plan(world({ bot("hurt", { health = 0.2 }), bot("fit", { x = 300 }) },
		{ threat("t1", 700) }), {})
	T.truthy(plan.advice.hurt.cover_bias > plan.advice.fit.cover_bias,
		"survival instinct: at twenty percent you get behind something")
end)

T.test("cover bias stays within zero and one", function()
	local C = fresh()
	for _, health in ipairs({ 0, 0.01, 0.5, 1 }) do
		local plan = C.plan(world({ bot("b1", { health = health }) }, { threat("t1", 300) }), {})
		local bias = plan.advice.b1.cover_bias
		T.truthy(bias >= 0 and bias <= 1, "out of range: " .. tostring(bias))
	end
end)

T.test("advice carries an expiry so a stale plan is never acted on", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1") }, { threat("t1", 500) }), { ttl = 0.75 })
	T.eq(plan.advice.b1.until_t, 100.75)
end)

T.test("the plan reports what it based itself on", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1"), bot("b2", { x = 200 }) },
		{ threat("t1", 500), threat("t2", 700) }), {})
	T.eq(plan.crew.threat_count, 2)
	T.eq(plan.crew.bot_count, 2)
end)

T.test("the same world produces the same plan every time", function()
	local C = fresh()
	local w = world({ bot("b1"), bot("b2", { x = 400 }), bot("b3", { x = 800 }) },
		{ threat("a", 500), threat("b", 500), threat("c", 900, { is_special = true }) })
	local function fingerprint()
		local plan = C.plan(w, { concentration = 0.6, allow_flanking = true })
		local out = {}
		for _, key in ipairs({ "b1", "b2", "b3" }) do
			local a = plan.advice[key]
			out[#out + 1] = key .. "=" .. (a and (a.focus_key .. "/" .. a.role) or "-")
		end
		return table.concat(out, ",")
	end
	T.eq(fingerprint(), fingerprint())
end)

T.test("planning does not mutate the world it was given", function()
	local C = fresh()
	local th = threat("t1", 500)
	local b = bot("b1")
	C.plan(world({ b }, { th }), {})
	T.eq(th.score, nil, "the caller's threat records are untouched")
	T.eq(b.role, nil, "and so are the bot records")
end)

T.test("previous focus is honoured through the switch cooldown", function()
	local C = fresh()
	local w = world({ bot("b1") }, { threat("a", 500), threat("b", 480) })
	local first = C.plan(w, { cooldown = 5 })
	local second = C.plan(w, { cooldown = 5, previous = first.focus })
	T.eq(second.advice.b1.focus_key, first.advice.b1.focus_key,
		"a bot must not re-pick between two near-identical targets every tick")
end)

T.test("the plan exposes its focus state for the next tick to build on", function()
	local C = fresh()
	local plan = C.plan(world({ bot("b1") }, { threat("t1", 500) }), {})
	T.truthy(plan.focus.b1, "the focus record is the input to the next tick's hysteresis")
	T.eq(plan.focus.b1.key, "t1")
end)
