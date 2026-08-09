-- Civilian Intelligence :: appraisal
--
-- Turns a decayed memory plus a personality into two numbers:
--
--   confidence  how sure this civilian is that something is badly wrong
--   fear        how much immediate danger they believe they are in right now
--
-- They are deliberately separate, and that separation is most of what makes the
-- resulting behaviour read as human. A civilian can be certain a robbery is
-- happening while standing somewhere they feel safe -- so they stay put and stay
-- quiet. Another can be terrified by a shot without any idea what is going on -- so
-- they bolt without ever reporting anything. Vanilla collapses both into one scare
-- meter, which is why its civilians either freeze or sprint with nothing in between.
--
-- WHERE THE WEIGHTS LIVE. What a percept is WORTH is decided when it is recorded
-- (runtime/percept.lua applies the gain_* settings), so memory already holds
-- weighted belief. This module only combines and shapes it. That keeps each config
-- knob with exactly one owner.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local CI = _G.CivilianIntelligence
local U = CI.util

local A = {}
CI.appraisal = A

-- The evidence at which confidence is exactly half, for a civilian of average nerve.
-- Every gain in config.SPEC is calibrated against this: one clear sighting is worth
-- 1.2, so seeing a masked, armed person once puts a civilian just past halfway.
A.KNEE = 1.0

-- How far personality may move that bar. At nerve +1 a civilian needs half again as
-- much evidence; at -1, half as much.
A.NERVE_RANGE = 0.5

-- Floors imposed by things nobody in the building could fail to notice. These are
-- global facts, not positional information -- knowing "an alarm is going off" is not
-- knowing where anyone is, so it grants no unfair advantage.
A.FLOOR_ALARM = 0.75
A.FLOOR_WEAPONS_HOT = 0.90

-- The evidence at which fear is half. Lower than the confidence knee: being shot at
-- frightens you a good deal faster than it explains anything.
A.FEAR_KNEE = 1.5

-- What a fresh sighting of a threat contributes to fear on its own.
A.FEAR_FRESH_SIGHTING = 1.0

local function field(m, name)
	if type(m) ~= "table" then return 0 end
	local v = U.num(m[name], 0)
	if v < 0 then return 0 end
	return v
end

local function trait(p, name)
	if type(p) ~= "table" then return 0 end
	return U.clamp(p[name], -1, 1)
end

-- The social channel, kept separate from first-hand evidence throughout.
--
-- It saturates before it is weighted, which is what stops a crowd bootstrapping
-- itself into a certainty no single civilian ever earned: the tenth panicking
-- neighbour is worth very little more than the third.
local function social_evidence(m, cfg, persona)
	local weight = U.num(cfg and cfg.social_weight, 0)
	if weight <= 0 then return 0 end

	local cap = U.num(cfg and cfg.social_cap, 3)
	local shared = U.saturate(field(m, "distress"), cap)

	-- sociability in [-1, 1] scales the channel between nothing and double.
	return shared * weight * (1 + trait(persona, "sociability"))
end

-- confidence: belief that something is wrong, from everything the civilian knows.
local function confidence_of(m, persona, cfg, world)
	local first_hand = field(m, "sight") + field(m, "gunfire") + field(m, "corpse")
	local evidence = first_hand + social_evidence(m, cfg, persona)

	-- A steadier civilian needs more of the same evidence to reach the same belief.
	-- The knee moves; the curve does not -- so enough evidence still convinces
	-- anyone. A civilian who could never be convinced would make stealth trivial.
	local knee = A.KNEE * (1 + trait(persona, "nerve") * A.NERVE_RANGE)
	local c = U.saturate(evidence, knee)

	-- Global facts raise a floor. They can only ever lift confidence: a
	-- well-founded belief must never be pulled down by them.
	if world then
		if world.weapons_hot then c = math.max(c, A.FLOOR_WEAPONS_HOT) end
		if world.alarm then c = math.max(c, A.FLOOR_ALARM) end
	end

	return U.clamp(c, 0, 1)
end

-- fear: immediate danger, which is a different question from understanding. Driven
-- by the things that are frightening in the moment rather than the things that are
-- informative -- gunfire and a threat seen just now, not a body across the room.
local function fear_of(m, persona, world)
	local danger = field(m, "gunfire")
	if world and world.threat_fresh then
		danger = danger + A.FEAR_FRESH_SIGHTING
	end

	local knee = A.FEAR_KNEE * (1 + trait(persona, "nerve") * A.NERVE_RANGE)
	local f = U.saturate(danger, knee)

	if world and world.weapons_hot then f = math.max(f, 0.5) end

	return U.clamp(f, 0, 1)
end

-- Evaluate one civilian. `m` is a memory snapshot (already decayed), `persona` its
-- traits, `cfg` a settings snapshot, `world` the handful of global facts anyone in
-- the building would have.
--
-- Reads only. Nothing it is handed is modified, so the same call can be made twice
-- -- by the decision pass and by a debug dump -- without the second answer differing.
function A.evaluate(m, persona, cfg, world)
	return {
		confidence = confidence_of(m, persona, cfg, world),
		fear = fear_of(m, persona, world),
	}
end
