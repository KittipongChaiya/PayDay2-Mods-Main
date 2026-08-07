-- Auto Loot Bots :: unit tests for the decision gate (v5 humanisation)
--
-- The gate is what stands between "the solver picked an action" and "the bot does
-- it". It holds a decision for the bot's reaction time, staggers when each bot
-- reconsiders, dithers when two options are too close to call, and loosens
-- destinations so a crew does not converge on one exact point.
--
-- The single most important property is at the bottom of this file: with
-- humanisation off, or intensity at zero, the gate must be COMPLETELY
-- transparent -- no delay, no stagger, no jitter. Anything else would mean the
-- feature cannot be turned off, only turned down.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load(intensity)
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/rng.lua")
	mock.load("config.lua")
	mock.load("human/persona.lua")
	mock.load("human/gate.lua")
	local ALB = _G.AutoLootBots
	ALB.settings.human_behavior = true
	ALB.settings.human_intensity = intensity or 100
	ALB.rng:seed(4242)
	return ALB
end

-- Pin a bot's persona so the timing under test is exact rather than drawn.
local function fix_persona(ALB, key, fields)
	ALB.persona._intensity = ALB.persona._intensity_now()
	if ALB.persona._cache[key] == nil then ALB.persona._count = ALB.persona._count + 1 end
	ALB.persona._cache[key] = {
		reaction = fields.reaction or 0, period = fields.period or 0,
		jitter = fields.jitter or 0, hesitation = fields.hesitation or 0,
		confirm = fields.confirm or 0, phase = fields.phase or 0,
	}
end

--== hesitation (pure) =======================================================

T.test("two clearly separated options do not read as a close call", function()
	local ALB = load()
	T.falsy(ALB.human_gate.hesitates(100, 40, 0.15))
end)

T.test("two nearly equal options do read as a close call", function()
	local ALB = load()
	T.truthy(ALB.human_gate.hesitates(100, 95, 0.15))
end)

T.test("with no runner-up there is nothing to hesitate about", function()
	local ALB = load()
	T.falsy(ALB.human_gate.hesitates(100, nil, 0.15))
	T.falsy(ALB.human_gate.hesitates(100, 0, 0.15))
end)

T.test("a zero threshold never hesitates", function()
	local ALB = load()
	T.falsy(ALB.human_gate.hesitates(100, 100, 0))
end)

T.test("hesitation is proportional, not absolute", function()
	-- A 5-point gap is a coin toss between two 100s and a landslide between two
	-- 6s, so the margin has to scale with the values being compared.
	local ALB = load()
	T.truthy(ALB.human_gate.hesitates(100, 95, 0.1))
	T.falsy(ALB.human_gate.hesitates(10, 5, 0.1))
end)

--== the reaction window =====================================================

T.test("a brand-new intention is never acted on instantly", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.3 })
	T.falsy(ALB.human_gate:propose("botA", "hold_cover", 0))
end)

T.test("an intention held long enough is committed to", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.3 })
	ALB.human_gate:propose("botA", "hold_cover", 0)
	T.falsy(ALB.human_gate:propose("botA", "hold_cover", 0.2), "still reacting")
	T.truthy(ALB.human_gate:propose("botA", "hold_cover", 0.31))
end)

T.test("changing your mind restarts the clock", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.3 })
	ALB.human_gate:propose("botA", "hold_cover", 0)
	ALB.human_gate:propose("botA", "regroup", 0.29)      -- switched intention
	T.falsy(ALB.human_gate:propose("botA", "regroup", 0.4), "0.11s into the new one")
	T.truthy(ALB.human_gate:propose("botA", "regroup", 0.6))
end)

T.test("each bot reacts on its own clock", function()
	local ALB = load()
	fix_persona(ALB, "fast", { reaction = 0.1 })
	fix_persona(ALB, "slow", { reaction = 0.5 })
	ALB.human_gate:propose("fast", "hold_cover", 0)
	ALB.human_gate:propose("slow", "hold_cover", 0)
	T.truthy(ALB.human_gate:propose("fast", "hold_cover", 0.2))
	T.falsy(ALB.human_gate:propose("slow", "hold_cover", 0.2))
end)

T.test("a zero reaction commits immediately, on the very first call", function()
	-- Not on the second call: a one-scan delay at zero intensity would mean the
	-- dial never truly reaches off.
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0 })
	T.truthy(ALB.human_gate:propose("botA", "hold_cover", 0))
end)

T.test("a double-take lengthens the reaction for that decision only", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.2, confirm = 1.0 })  -- always double-takes
	ALB.human_gate:propose("botA", "hold_cover", 0)
	T.falsy(ALB.human_gate:propose("botA", "hold_cover", 0.25),
		"a confirmed decision takes longer than the base reaction")
	T.truthy(ALB.human_gate:propose("botA", "hold_cover", 0.45))
end)

T.test("the double-take is decided once per intention, not re-rolled per call", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.2, confirm = 0.5 })
	ALB.human_gate:propose("botA", "hold_cover", 0)
	local window = ALB.human_gate._state["botA"].window
	for i = 1, 10 do ALB.human_gate:propose("botA", "hold_cover", i * 0.01) end
	T.eq(ALB.human_gate._state["botA"].window, window,
		"re-rolling every scan would make the delay jitter instead of hold")
end)

--== staggered re-evaluation =================================================

T.test("a bot reconsiders on its own period, not every scan", function()
	local ALB = load()
	fix_persona(ALB, "botA", { period = 1.0, phase = 0 })
	T.truthy(ALB.human_gate:due("botA", 0), "the first look is always allowed")
	T.falsy(ALB.human_gate:due("botA", 0.4))
	T.falsy(ALB.human_gate:due("botA", 0.9))
	T.truthy(ALB.human_gate:due("botA", 1.1))
end)

T.test("bots with the same period still reconsider on different scans", function()
	-- Without a per-bot phase, a crew would drift into lockstep and reconsider
	-- together -- the synchronisation this layer exists to break.
	local ALB = load()
	fix_persona(ALB, "botA", { period = 1.0, phase = 0.0 })
	fix_persona(ALB, "botB", { period = 1.0, phase = 0.5 })
	ALB.human_gate:due("botA", 0)
	ALB.human_gate:due("botB", 0)
	T.truthy(ALB.human_gate:due("botA", 1.05))
	T.falsy(ALB.human_gate:due("botB", 1.05), "B is half a cycle behind A")
	T.truthy(ALB.human_gate:due("botB", 1.6))
end)

T.test("a zero period means reconsider every scan, exactly as v4 does", function()
	local ALB = load()
	fix_persona(ALB, "botA", { period = 0 })
	for i = 1, 5 do T.truthy(ALB.human_gate:due("botA", i * 0.1)) end
end)

--== movement variation ======================================================

T.test("a destination is offset within the persona's jitter radius", function()
	local ALB = load()
	fix_persona(ALB, "botA", { jitter = 100 })
	local origin = _G.Vector3(1000, 2000, 300)
	for _ = 1, 40 do
		local p = ALB.human_gate:vary("botA", origin)
		T.truthy(mock.is_vec3(p), "the result must be a real Vector3")
		T.truthy(mvector3.distance(p, origin) <= 100 * 1.74,
			"offset beyond the radius: " .. mvector3.distance(p, origin))
		T.eq(p.z, 300, "height must not be jittered -- that is how a bot ends up in a floor")
	end
end)

T.test("a zero jitter returns the exact position", function()
	local ALB = load()
	fix_persona(ALB, "botA", { jitter = 0 })
	local origin = _G.Vector3(1000, 2000, 300)
	local p = ALB.human_gate:vary("botA", origin)
	T.eq(p.x, 1000)
	T.eq(p.y, 2000)
end)

T.test("vary tolerates a missing position", function()
	local ALB = load()
	fix_persona(ALB, "botA", { jitter = 100 })
	T.eq(ALB.human_gate:vary("botA", nil), nil)
end)

--== the off switch ==========================================================

T.test("with humanisation off the gate is completely transparent", function()
	local ALB = load()
	ALB.settings.human_behavior = false
	fix_persona(ALB, "botA", { reaction = 5, period = 5, jitter = 500, hesitation = 0.5 })
	T.truthy(ALB.human_gate:propose("botA", "hold_cover", 0), "no delay")
	T.truthy(ALB.human_gate:due("botA", 0), "no stagger")
	T.truthy(ALB.human_gate:due("botA", 0.01), "still no stagger")
	local origin = _G.Vector3(10, 20, 30)
	T.eq(ALB.human_gate:vary("botA", origin), origin, "no jitter, and the same object")
	T.falsy(ALB.human_gate:dithers("botA", 100, 99), "no hesitation")
end)

T.test("at zero intensity the gate is transparent even when switched on", function()
	local ALB = load(0)
	T.truthy(ALB.human_gate:propose("botA", "hold_cover", 0))
	T.truthy(ALB.human_gate:due("botA", 0))
	T.truthy(ALB.human_gate:due("botA", 0.01))
	local origin = _G.Vector3(10, 20, 30)
	T.eq(ALB.human_gate:vary("botA", origin).x, 10)
	T.falsy(ALB.human_gate:dithers("botA", 100, 99.9))
end)

T.test("dithers reads the bot's own hesitation threshold", function()
	local ALB = load()
	fix_persona(ALB, "decisive", { hesitation = 0 })
	fix_persona(ALB, "dithery", { hesitation = 0.2 })
	T.falsy(ALB.human_gate:dithers("decisive", 100, 95))
	T.truthy(ALB.human_gate:dithers("dithery", 100, 95))
end)

--== lifecycle ===============================================================

T.test("forget clears one bot's timing state", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.3 })
	ALB.human_gate:propose("botA", "hold_cover", 0)
	ALB.human_gate:forget("botA")
	T.falsy(ALB.human_gate:propose("botA", "hold_cover", 10),
		"a forgotten bot starts its reaction over")
end)

T.test("reset clears every bot's timing state", function()
	local ALB = load()
	fix_persona(ALB, "botA", { reaction = 0.3 })
	ALB.human_gate:propose("botA", "hold_cover", 0)
	ALB.human_gate:reset()
	T.eq(next(ALB.human_gate._state), nil)
end)

T.test("the gate works with opaque engine keys", function()
	local ALB = load()
	local key = mock.opaque_key("botA")
	local ok = pcall(function()
		ALB.human_gate:propose(key, "hold_cover", 0)
		ALB.human_gate:due(key, 0)
		ALB.human_gate:vary(key, _G.Vector3(1, 2, 3))
		ALB.human_gate:dithers(key, 10, 9)
	end)
	T.truthy(ok)
end)
