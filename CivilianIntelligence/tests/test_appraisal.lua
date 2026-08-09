-- Civilian Intelligence :: appraisal
--
-- Turns a decayed memory plus a personality into two numbers:
--
--   confidence  how sure this civilian is that something is badly wrong
--   fear        how much immediate danger they believe they are in right now
--
-- They are deliberately separate. A civilian can be certain a robbery is happening
-- (high confidence) while standing somewhere safe (low fear), and can be terrified
-- by a shot without having any idea what is going on. Vanilla collapses both into
-- one scare meter, which is why its civilians either freeze or sprint with nothing
-- in between.
--
-- The gains that decide what a percept is WORTH are applied when it is recorded, so
-- memory already holds weighted belief. This module only combines and shapes it.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("mind/persona.lua")
mock.load("mind/appraisal.lua")
local A, P = CI.appraisal, CI.persona

local function mem(t)
	t = t or {}
	return {
		sight = t.sight or 0, gunfire = t.gunfire or 0,
		corpse = t.corpse or 0, distress = t.distress or 0,
	}
end

local CFG = { social_weight = 0.55, social_cap = 3.0 }
local NEUTRAL = P.neutral()
local CALM = {} -- an empty world: nothing globally known

local function conf(m, persona, cfg, world)
	return A.evaluate(mem(m), persona or NEUTRAL, cfg or CFG, world or CALM).confidence
end

--============================================================================
-- shape and range
--============================================================================

T.test("an appraisal always carries both numbers", function()
	local a = A.evaluate(mem(), NEUTRAL, CFG, CALM)
	T.eq(type(a.confidence), "number", "confidence is a number")
	T.eq(type(a.fear), "number", "fear is a number")
end)

T.test("a civilian who has perceived nothing is certain of nothing", function()
	local a = A.evaluate(mem(), NEUTRAL, CFG, CALM)
	T.eq(a.confidence, 0, "no evidence, no confidence")
	T.eq(a.fear, 0, "and nothing to be afraid of")
end)

T.test("both outputs stay inside [0, 1] however extreme the input", function()
	for _, v in ipairs({ 0, 0.5, 5, 1e6 }) do
		local a = A.evaluate(
			mem({ sight = v, gunfire = v, corpse = v, distress = v }),
			NEUTRAL, CFG, { alarm = true, weapons_hot = true, threat_fresh = true })
		T.between(a.confidence, 0, 1, "confidence out of range at " .. v)
		T.between(a.fear, 0, 1, "fear out of range at " .. v)
	end
end)

T.test("confidence approaches certainty but never claims it", function()
	local a = A.evaluate(mem({ sight = 1e6 }), NEUTRAL, CFG, CALM)
	T.lt(a.confidence, 1, "a civilian is never absolutely certain")
	T.gt(a.confidence, 0.95, "but can get very close")
end)

--============================================================================
-- monotonicity -- more evidence never means less belief
--============================================================================

T.test("more of any single kind of evidence never lowers confidence", function()
	for _, field in ipairs({ "sight", "gunfire", "corpse", "distress" }) do
		local previous = -1
		for _, v in ipairs({ 0, 0.5, 1, 2, 5, 20 }) do
			local c = conf({ [field] = v })
			T.gte(c, previous, field .. " lowered confidence going to " .. v)
			previous = c
		end
	end
end)

T.test("evidence of different kinds adds up", function()
	local sight_only = conf({ sight = 1 })
	local both = conf({ sight = 1, gunfire = 1 })
	T.gt(both, sight_only, "a shot heard on top of a sighting is more convincing than the sighting alone")
end)

--============================================================================
-- the social channel
--============================================================================

T.test("a neighbour's distress raises confidence, but is worth less than seeing it yourself", function()
	T.gt(conf({ distress = 1 }), 0, "hearing someone panic means something")
	T.lt(conf({ distress = 1 }), conf({ sight = 1 }), "but second-hand evidence is worth less than first-hand")
end)

T.test("a room already in panic does not become infinitely more convincing", function()
	-- Saturation is what stops a crowd bootstrapping itself into certainty that no
	-- single civilian ever earned.
	local three = conf({ distress = 3 })
	local thirty = conf({ distress = 30 })
	T.gt(thirty, three, "more panic is still more")
	T.lt(thirty - three, three, "but with sharply diminishing returns")
end)

T.test("social weight scales the social channel and nothing else", function()
	local deaf = { social_weight = 0, social_cap = 3 }
	T.eq(conf({ distress = 5 }, NEUTRAL, deaf), 0, "at zero weight a neighbour's panic says nothing")
	T.near(conf({ sight = 1 }, NEUTRAL, deaf), conf({ sight = 1 }, NEUTRAL, CFG), 1e-9,
		"and first-hand evidence is unaffected")
end)

T.test("a sociable civilian is moved more by neighbours, an aloof one less", function()
	local sociable = { nerve = 0, compliance = 0, initiative = 0, sociability = 1, resolve = 0 }
	local aloof = { nerve = 0, compliance = 0, initiative = 0, sociability = -1, resolve = 0 }
	T.gt(conf({ distress = 2 }, sociable), conf({ distress = 2 }, aloof),
		"sociability must change how much a neighbour counts")
	T.near(conf({ sight = 1 }, sociable), conf({ sight = 1 }, aloof), 1e-9,
		"but must not change what the civilian saw themselves")
end)

--============================================================================
-- personality
--============================================================================

T.test("a steadier civilian needs more evidence to reach the same belief", function()
	local steady = { nerve = 1, compliance = 0, initiative = 0, sociability = 0, resolve = 0 }
	local jumpy = { nerve = -1, compliance = 0, initiative = 0, sociability = 0, resolve = 0 }
	T.lt(conf({ sight = 1 }, steady), conf({ sight = 1 }, NEUTRAL), "nerve raises the bar")
	T.gt(conf({ sight = 1 }, jumpy), conf({ sight = 1 }, NEUTRAL), "and its absence lowers it")
end)

T.test("personality changes how fast belief arrives, never whether it can", function()
	-- However steady, enough evidence must still convince: a civilian who could
	-- never be convinced would be a bug that makes stealth trivially safe.
	local steady = { nerve = 1, compliance = 0, initiative = 0, sociability = 0, resolve = 0 }
	T.gt(conf({ sight = 50 }, steady), 0.9, "overwhelming evidence convinces even the steadiest")
end)

--============================================================================
-- global facts -- things anyone in the building would know
--============================================================================

T.test("an alarm already raised is knowledge every civilian has", function()
	local quiet = A.evaluate(mem(), NEUTRAL, CFG, CALM).confidence
	local alarmed = A.evaluate(mem(), NEUTRAL, CFG, { alarm = true }).confidence
	T.gt(alarmed, quiet, "a blaring alarm is not something you can be unaware of")
	T.gte(alarmed, A.FLOOR_ALARM, "and it puts a floor under confidence")
end)

T.test("an open firefight is more obvious still", function()
	local alarmed = A.evaluate(mem(), NEUTRAL, CFG, { alarm = true }).confidence
	local shooting = A.evaluate(mem(), NEUTRAL, CFG, { weapons_hot = true }).confidence
	T.gt(shooting, alarmed, "people shooting is less deniable than a bell ringing")
end)

T.test("a global floor lifts confidence but never lowers it", function()
	local certain = mem({ sight = 20, gunfire = 20, corpse = 20 })
	local without = A.evaluate(certain, NEUTRAL, CFG, CALM).confidence
	local with = A.evaluate(certain, NEUTRAL, CFG, { alarm = true, weapons_hot = true }).confidence
	T.gte(with, without, "a floor must never pull a well-founded belief down")
end)

--============================================================================
-- fear
--============================================================================

T.test("fear tracks immediate danger, not understanding", function()
	local a = A.evaluate(mem({ gunfire = 2 }), NEUTRAL, CFG, CALM)
	local b = A.evaluate(mem({ corpse = 2 }), NEUTRAL, CFG, CALM)
	T.gt(a.fear, b.fear, "gunfire nearby is more frightening than a body across the room")
	T.gt(b.confidence, 0, "though the body is better evidence")
end)

T.test("a threat seen recently is frightening; the same threat long ago is not", function()
	local fresh = A.evaluate(mem({ sight = 1 }), NEUTRAL, CFG, { threat_fresh = true }).fear
	local stale = A.evaluate(mem({ sight = 1 }), NEUTRAL, CFG, { threat_fresh = false }).fear
	T.gt(fresh, stale, "a fresh sighting is the thing that frightens")
end)

T.test("a steadier civilian is less frightened by the same event", function()
	local steady = { nerve = 1, compliance = 0, initiative = 0, sociability = 0, resolve = 0 }
	T.lt(A.evaluate(mem({ gunfire = 2 }), steady, CFG, CALM).fear,
		A.evaluate(mem({ gunfire = 2 }), NEUTRAL, CFG, CALM).fear,
		"nerve dampens fear as well as belief")
end)

--============================================================================
-- robustness and determinism
--============================================================================

T.test("the same inputs always give the same appraisal", function()
	local m = mem({ sight = 1, gunfire = 0.5, distress = 2 })
	local first = A.evaluate(m, NEUTRAL, CFG, { alarm = true })
	for _ = 1, 50 do
		local again = A.evaluate(m, NEUTRAL, CFG, { alarm = true })
		T.eq(again.confidence, first.confidence, "confidence is deterministic")
		T.eq(again.fear, first.fear, "and so is fear")
	end
end)

T.test("evaluating does not modify what it was handed", function()
	local m = mem({ sight = 1, distress = 2 })
	A.evaluate(m, NEUTRAL, CFG, CALM)
	T.eq(m.sight, 1, "the memory snapshot is untouched")
	T.eq(m.distress, 2, "in every field")
end)

T.test("garbage in never produces garbage out", function()
	for _, bad_mem in ipairs({ {}, { sight = 0 / 0, gunfire = math.huge, corpse = "x", distress = {} } }) do
		for _, bad_persona in ipairs({ {}, NEUTRAL }) do
			for _, bad_cfg in ipairs({ {}, CFG }) do
				local a = A.evaluate(bad_mem, bad_persona, bad_cfg, CALM)
				T.between(a.confidence, 0, 1, "confidence stays valid")
				T.between(a.fear, 0, 1, "fear stays valid")
			end
		end
	end
	local a = A.evaluate(nil, nil, nil, nil)
	T.between(a.confidence, 0, 1, "even with nothing at all")
	T.between(a.fear, 0, 1, "in both outputs")
end)
