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

T.test("pick() prefers the focus only when it is a live combat-ready attention", function()
	local TG = load()
	local opts = { react_combat = 4, range = 3000 }
	local focus = { u_key = "F", identified = true, verified = true,
		reaction = 5, dist = 1000 }
	T.eq(TG.pick("V", focus, opts), "focus")
	T.eq(TG.pick("V", nil, opts), "vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = false, verified = true,
		reaction = 5, dist = 1000 }, opts), "vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = true, verified = true,
		reaction = 2, dist = 1000 }, opts), "vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = true, verified = true,
		reaction = 5, dist = 9000 }, opts), "vanilla")
end)

T.test("pick() refuses a focus the bot cannot see", function()
	local TG = load()
	-- Vanilla grants its top priority band only to a VISIBLE dangerous special;
	-- the focus must meet the same bar, or a bot whose own pick was a visible cop
	-- gets re-aimed at a wall.
	local opts = { react_combat = 4, range = 3000 }
	T.eq(TG.pick("V", { u_key = "F", identified = true, verified = false,
		reaction = 5, dist = 1000 }, opts), "vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = true,
		reaction = 5, dist = 1000 }, opts), "vanilla",
		"a missing verified flag must read as not visible")
end)

T.test("install() declines gracefully when the engine class is absent", function()
	local TG = load()
	_G.TeamAILogicIdle = nil
	T.falsy(TG.install(), "no class, no hook, no error")
end)

T.test("the installed wrapper swaps the vanilla pick for the focus target", function()
	local TG = load()
	local ALB = _G.AutoLootBots

	-- A stand-in class with a vanilla selection that always picks V.
	local att_V = { u_key = "V", identified = true, verified = true, reaction = 5 }
	local att_F = { u_key = "F", identified = true, verified = true, reaction = 5,
		m_pos = _G.Vector3(0, 0, 0) }
	_G.TeamAILogicIdle = {
		_get_priority_attention = function(_data, _objects) return att_V, 3, 5 end,
	}
	_G.AIAttentionObject = { REACT_COMBAT = 4 }

	-- A stand-in brain that focuses F.
	ALB.combat_brain = {
		targeting_active = function() return true end,
		focus_u_key = function() return "F" end,
	}
	ALB.settings = ALB.settings or {}
	ALB.settings.combat_brain_range = 3000

	T.truthy(TG.install(), "the hook must install against the stand-in class")
	local data = { m_pos = _G.Vector3(0, 0, 0) }
	local best = _G.TeamAILogicIdle._get_priority_attention(data, { F = att_F, V = att_V })
	T.eq(best, att_F, "the crew focus must win the attention contest")

	-- A focus behind a wall (not verified) must not steal the bot's aim.
	att_F.verified = false
	best = _G.TeamAILogicIdle._get_priority_attention(data, { F = att_F, V = att_V })
	T.eq(best, att_V, "an unseen focus must leave vanilla's visible pick alone")
	att_F.verified = true

	-- With the brain inactive the wrapper is transparent.
	ALB.combat_brain.targeting_active = function() return false end
	best = _G.TeamAILogicIdle._get_priority_attention(data, { F = att_F, V = att_V })
	T.eq(best, att_V, "an inactive brain must change nothing")

	_G.TeamAILogicIdle = nil
	_G.AIAttentionObject = nil
end)
