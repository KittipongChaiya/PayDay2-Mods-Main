-- command/roles.lua -- who anchors, who flanks, who goes and picks people up.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("world/geometry.lua")
	return mock.load("command/roles.lua")
end

local function bot(key, o)
	o = o or {}
	return {
		key = key,
		pos = { x = o.x or 0, y = o.y or 0, z = 0 },
		health = o.health or 1,
		downed = o.downed or false,
	}
end

local function threat(key, x)
	return { key = key, pos = { x = x, y = 0, z = 0 }, dis = math.abs(x), score = 100 }
end

T.test("with nothing happening every bot anchors", function()
	local R = fresh()
	local out = R.assign({ bot("b1"), bot("b2") }, {}, { t = 0 })
	T.eq(out.b1, R.ANCHOR)
	T.eq(out.b2, R.ANCHOR)
end)

T.test("a downed bot is never given a role of its own", function()
	local R = fresh()
	local out = R.assign({ bot("b1"), bot("down", { downed = true }) }, {}, { t = 0 })
	T.eq(out.down, R.DOWNED)
end)

T.test("a badly hurt bot is never sent to flank", function()
	local R = fresh()
	local out = R.assign({
		bot("hurt", { health = 0.15, x = 100 }),
		bot("fit", { health = 1, x = 200 }),
	}, { threat("t1", 900), threat("t2", 950) }, { t = 0, allow_flanking = true })
	T.ne(out.hurt, R.FLANKER, "a bot at fifteen percent should be behind cover, not going wide")
end)

T.test("a flanker is nominated when the crew can spare one", function()
	local R = fresh()
	local out = R.assign({ bot("b1", { x = 0 }), bot("b2", { x = 200 }), bot("b3", { x = 400 }) },
		{ threat("t1", 1500) }, { t = 0, allow_flanking = true })
	local flankers = 0
	for _, role in pairs(out) do if role == R.FLANKER then flankers = flankers + 1 end end
	T.eq(flankers, 1)
end)

T.test("nobody flanks when flanking is switched off", function()
	local R = fresh()
	local out = R.assign({ bot("b1"), bot("b2", { x = 200 }), bot("b3", { x = 400 }) },
		{ threat("t1", 1500) }, { t = 0, allow_flanking = false })
	for _, role in pairs(out) do T.ne(role, R.FLANKER) end
end)

T.test("a lone bot never flanks", function()
	local R = fresh()
	local out = R.assign({ bot("b1") }, { threat("t1", 900) }, { t = 0, allow_flanking = true })
	T.eq(out.b1, R.ANCHOR, "somebody has to hold the angle that is already covered")
end)

T.test("nobody flanks with no threats to flank", function()
	local R = fresh()
	local out = R.assign({ bot("b1"), bot("b2", { x = 200 }), bot("b3", { x = 400 }) },
		{}, { t = 0, allow_flanking = true })
	for _, role in pairs(out) do T.ne(role, R.FLANKER) end
end)

T.test("reviving is left to the engine's own special objective", function()
	-- TeamAILogicDisabled._register_revive_SO publishes a revive SO the moment a
	-- bot goes down, with the nav_seg, act variant and cancellation callbacks a
	-- revive actually needs. Nominating our own rescuer would duplicate it badly.
	local R = fresh()
	T.eq(R.RESCUER, nil, "this mod must not grow its own rescue role")
	local out = R.assign({ bot("b1"), bot("down", { downed = true }) }, { threat("t1", 500) }, { t = 0 })
	T.eq(out.b1, R.ANCHOR)
	T.eq(out.down, R.DOWNED)
end)

T.test("assignment is deterministic when bots are interchangeable", function()
	local R = fresh()
	local bots = { bot("b1"), bot("b2"), bot("b3", { downed = true }) }
	local function run()
		local out = R.assign(bots, { threat("t1", 500) }, { t = 0, allow_flanking = true })
		return out.b1 .. "," .. out.b2 .. "," .. out.b3
	end
	T.eq(run(), run())
end)

T.test("assignment does not mutate the bot records", function()
	local R = fresh()
	local b = bot("b1")
	R.assign({ b }, { threat("t1", 500) }, { t = 0 })
	T.eq(b.role, nil)
end)
