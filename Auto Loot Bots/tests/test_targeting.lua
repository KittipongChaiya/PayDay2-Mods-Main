-- Auto Loot Bots :: targeting scoring + focus election (v5.8)
--
-- Pure functions, exhaustively pinned: the focus target is what every bot's
-- trigger finger follows, so the ordering rules (specials first, closer first,
-- current holder sticky) are behaviour, not implementation detail.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("combat_ai/targeting.lua")
	return _G.AutoLootBots.targeting
end

T.test("a special outscores an ordinary enemy at the same distance", function()
	local TG = load()
	local special = TG.score({ type = "taser", dist = 1000 }, { range = 3000 })
	local plain = TG.score({ type = nil, dist = 1000 }, { range = 3000 })
	T.truthy(special > plain, "specials must be prioritised")
end)

T.test("a closer enemy of the same type outscores a farther one", function()
	local TG = load()
	local near = TG.score({ type = "tank", dist = 500 }, { range = 3000 })
	local far = TG.score({ type = "tank", dist = 2500 }, { range = 3000 })
	T.truthy(near > far, "proximity must matter")
end)

T.test("an enemy beyond range scores zero", function()
	local TG = load()
	T.eq(TG.score({ type = "tank", dist = 5000 }, { range = 3000 }), 0)
end)

T.test("election picks the highest scorer", function()
	local TG = load()
	local key = TG.elect({
		{ key = "a", type = nil, dist = 500 },
		{ key = "b", type = "spooc", dist = 1500 },
		{ key = "c", type = nil, dist = 2500 },
	}, { range = 3000 })
	T.eq(key, "b", "the cloaker must win over closer ordinary enemies")
end)

T.test("election returns nil when every enemy is out of range", function()
	local TG = load()
	local key = TG.elect({ { key = "a", dist = 9000 } }, { range = 3000 })
	T.eq(key, nil)
end)

T.test("the current focus is sticky against a marginal rival", function()
	local TG = load()
	-- Two identical specials: without hysteresis the tie-break decides; with the
	-- current holder set, the holder must keep the job.
	local rows = {
		{ key = "a", type = "tank", dist = 1000 },
		{ key = "b", type = "tank", dist = 1000 },
	}
	T.eq(TG.elect(rows, { range = 3000 }), "a", "tie must break deterministically")
	T.eq(TG.elect(rows, { range = 3000, current = "b", hysteresis = 1.3 }), "b",
		"the incumbent must survive a tie")
end)

T.test("a decisively better rival still takes focus from the incumbent", function()
	local TG = load()
	local key = TG.elect({
		{ key = "old", type = nil, dist = 2500 },
		{ key = "new", type = "spooc", dist = 400 },
	}, { range = 3000, current = "old", hysteresis = 1.3 })
	T.eq(key, "new", "hysteresis must not glue focus to a stale target")
end)

T.test("scoring never raises on a malformed row", function()
	local TG = load()
	local ok = pcall(function()
		TG.score({}, {})
		TG.elect({ {} }, {})
	end)
	T.truthy(ok, "malformed rows must degrade, not raise")
end)
