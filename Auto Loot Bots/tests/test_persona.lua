-- Auto Loot Bots :: unit tests for bot personas (v5 humanisation)
--
-- A persona is the small bundle of numbers that makes one bot behave slightly
-- unlike another: how fast it reacts, how often it reconsiders, how loosely it
-- positions, how readily it dithers. Two properties matter more than the values
-- themselves.
--
-- First, personas are DERIVED, not stored: the same heist gives the same bot the
-- same persona, so a run can be replayed from a log. Second, intensity 0 must
-- produce a persona that is indistinguishable from no humanisation at all --
-- that is what makes the feature genuinely dial-able rather than merely
-- switchable.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/rng.lua")
	mock.load("config.lua")
	mock.load("human/persona.lua")
	return _G.AutoLootBots
end

--== pure construction =======================================================

T.test("a full-intensity persona lands inside every configured range", function()
	local ALB = load()
	ALB.rng:seed(1)
	for i = 1, 50 do
		local p = ALB.persona.build(ALB.rng:stream("bot" .. i), 1, ALB.C)
		T.truthy(p.reaction >= ALB.C.human_reaction_min and p.reaction <= ALB.C.human_reaction_max,
			"reaction out of range: " .. p.reaction)
		T.truthy(p.period >= ALB.C.human_period_min and p.period <= ALB.C.human_period_max,
			"period out of range: " .. p.period)
		T.truthy(p.jitter >= 0 and p.jitter <= ALB.C.human_jitter_max)
		T.truthy(p.hesitation >= 0 and p.hesitation <= ALB.C.human_hesitation_max)
		T.truthy(p.confirm >= 0 and p.confirm <= ALB.C.human_confirm_max)
		T.truthy(p.phase >= 0 and p.phase <= p.period)
	end
end)

T.test("intensity zero produces a persona identical to no humanisation", function()
	-- The dial has to reach "off" at its bottom, or it is a switch with extra
	-- steps. Every downstream check treats a zero as "do not delay/vary at all".
	local ALB = load()
	ALB.rng:seed(1)
	local p = ALB.persona.build(ALB.rng:stream("bot1"), 0, ALB.C)
	T.eq(p.reaction, 0)
	T.eq(p.period, 0)
	T.eq(p.jitter, 0)
	T.eq(p.hesitation, 0)
	T.eq(p.confirm, 0)
end)

T.test("intensity scales a persona proportionally", function()
	local ALB = load()
	ALB.rng:seed(1)
	local full = ALB.persona.build(ALB.rng:stream("bot1"), 1, ALB.C)
	ALB.rng:seed(1)
	local half = ALB.persona.build(ALB.rng:stream("bot1"), 0.5, ALB.C)
	T.near(half.reaction, full.reaction * 0.5, 1e-9)
	T.near(half.jitter, full.jitter * 0.5, 1e-9)
end)

T.test("intensity is clamped to a sane range", function()
	local ALB = load()
	ALB.rng:seed(1)
	local over = ALB.persona.build(ALB.rng:stream("b"), 5, ALB.C)
	ALB.rng:seed(1)
	local full = ALB.persona.build(ALB.rng:stream("b"), 1, ALB.C)
	T.eq(over.reaction, full.reaction)
	ALB.rng:seed(1)
	T.eq(ALB.persona.build(ALB.rng:stream("b"), -3, ALB.C).reaction, 0)
end)

T.test("different bots get noticeably different personas", function()
	local ALB = load()
	ALB.rng:seed(1)
	local a = ALB.persona.build(ALB.rng:stream("botA"), 1, ALB.C)
	local b = ALB.persona.build(ALB.rng:stream("botB"), 1, ALB.C)
	T.falsy(a.reaction == b.reaction and a.period == b.period,
		"two bots drawing identical personas would defeat the point")
end)

--== the registry ============================================================

T.test("a bot keeps one persona for the whole heist", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed(7)
	local first = ALB.persona:of("botA")
	T.eq(ALB.persona:of("botA"), first, "the same table, not merely equal values")
end)

T.test("the same heist gives the same bot the same persona", function()
	-- Reproducibility: a flight-recorder dump is only re-readable if the bots
	-- behave the same way on a replay.
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed_from("branchbank")
	local a = ALB.persona:of("botA").reaction
	ALB.persona:reset()
	ALB.rng:seed_from("branchbank")
	T.eq(ALB.persona:of("botA").reaction, a)
end)

T.test("a different heist gives different personas", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed_from("branchbank")
	local a = ALB.persona:of("botA").reaction
	ALB.persona:reset()
	ALB.rng:seed_from("firestarter")
	T.falsy(ALB.persona:of("botA").reaction == a)
end)

T.test("one bot's persona does not depend on how many others were asked for first", function()
	-- Personas come from per-bot substreams, so a bot joining or dying mid-heist
	-- must not re-roll everybody else.
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed(42)
	local alone = ALB.persona:of("botC").reaction

	ALB.persona:reset()
	ALB.rng:seed(42)
	ALB.persona:of("botA")
	ALB.persona:of("botB")
	T.eq(ALB.persona:of("botC").reaction, alone)
end)

T.test("the intensity setting drives the personas handed out", function()
	local ALB = load()
	ALB.rng:seed(3)
	ALB.settings.human_intensity = 0
	T.eq(ALB.persona:of("botA").reaction, 0)
	ALB.persona:reset()
	ALB.settings.human_intensity = 100
	T.truthy(ALB.persona:of("botA").reaction > 0)
end)

T.test("changing intensity re-derives the personas rather than serving stale ones", function()
	local ALB = load()
	ALB.rng:seed(3)
	ALB.settings.human_intensity = 100
	T.truthy(ALB.persona:of("botA").reaction > 0)
	ALB.settings.human_intensity = 0
	T.eq(ALB.persona:of("botA").reaction, 0, "a live options change must take effect")
end)

T.test("forget drops one bot without disturbing the others", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed(5)
	local b = ALB.persona:of("botB")
	ALB.persona:of("botA")
	ALB.persona:forget("botA")
	T.eq(ALB.persona:count(), 1)
	T.eq(ALB.persona:of("botB"), b)
end)

T.test("reset clears every persona", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed(5)
	ALB.persona:of("botA")
	ALB.persona:of("botB")
	ALB.persona:reset()
	T.eq(ALB.persona:count(), 0)
end)

T.test("personas work with opaque engine keys", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	ALB.rng:seed(5)
	local key = mock.opaque_key("botA")
	local p = ALB.persona:of(key)
	T.truthy(p.reaction >= 0)
	T.eq(ALB.persona:of(key), p, "the same key must resolve to the same persona")
end)

T.test("an unseeded generator still yields usable personas", function()
	local ALB = load()
	ALB.settings.human_intensity = 100
	local p = ALB.persona:of("botA")
	T.truthy(p.reaction > 0)
end)
