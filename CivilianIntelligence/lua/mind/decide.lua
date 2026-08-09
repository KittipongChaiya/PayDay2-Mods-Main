-- Civilian Intelligence :: the decision
--
-- Turns an appraisal and a personality into an INTENT: a set of adjustments to
-- decisions vanilla is about to make anyway.
--
--   react_delay_s   extra seconds before panic sets in        (>= 0, always)
--   report_delay_s  extra seconds before the police are called (>= 0, always)
--   evac_shift_s    shift on the run-for-the-exit timer        (symmetric about 0)
--   compliance_mul  scales the submission one shout confers    (> 0, bounded below)
--
-- Every field is a MODIFIER, never a command. Nothing here decides that a civilian
-- flees, hides or reports -- vanilla decides all of that. This only says by how much
-- to nudge the timing and the shape of what vanilla was going to do. That is what
-- lets the mod extend civilian AI rather than replace it, and it is why other mods
-- hooking the same functions keep working.
--
-- THIS IS WHERE FAIRNESS LIVES. The invariants are enforced here, in one place, on
-- the way out -- not scattered across the actuator where each lever could forget one.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local CI = _G.CivilianIntelligence
local U = CI.util

local D = {}
CI.decide = D

-- How far `initiative` may shorten hesitation. Bounded well below 1 so even the most
-- decisive civilian still pauses when they genuinely do not know what is happening.
D.INITIATIVE_RANGE = 0.6

-- How much raw fear adds to compliance. Someone already terrified does what they are
-- told; this is the part of obedience that is not personality.
D.FEAR_COMPLIANCE = 0.5

-- The ceiling on compliance. Above 1 a shout lands harder than vanilla, which is
-- fine -- it still takes one shout, just with more headroom against later scares.
D.MAX_COMPLIANCE_MUL = 2.0

local function trait(p, name)
	if type(p) ~= "table" then return 0 end
	return U.clamp(p[name], -1, 1)
end

-- An intent that changes nothing. Returned whenever the mod is switched off, the
-- game build is unrecognised, the frame budget is exhausted, or this is a client --
-- so "stand down" is one value rather than a special case at every call site.
function D.identity(cfg)
	return {
		react_delay_s = 0,
		report_delay_s = 0,
		evac_shift_s = 0,
		compliance_mul = 1,
	}
end

-- How much this civilian is still dithering: 1 when they have no idea what is
-- happening, falling to 0 at the confidence threshold and staying there.
--
-- Reaching exactly zero at the threshold is the whole basis of the fairness claim: a
-- civilian who has genuinely seen what is going on acts on vanilla's own schedule,
-- so the mod cannot be used to make stealth easy by dragging every report out.
local function hesitation_of(appraisal, persona, cfg)
	local threshold = U.clamp(cfg and cfg.report_threshold, 0, 1)
	local confidence = U.clamp(appraisal and appraisal.confidence, 0, 1)

	-- A threshold of zero means "never hesitate", which is the honest reading: there
	-- is no confidence below it to be uncertain about.
	if threshold <= 0 then return 0 end

	local h = 1 - U.clamp(confidence / threshold, 0, 1)

	-- Decisiveness shortens the pause. It can never extend it past the ceiling nor
	-- shorten it below nothing, both of which the clamp guarantees.
	return U.clamp(h * (1 - trait(persona, "initiative") * D.INITIATIVE_RANGE), 0, 1)
end

-- How readily a shout lands.
--
-- The floor is the fairness bound: compliance_mul scales the submission one shout
-- confers, and vanilla's single shout maxes the meter -- so a multiplier of 1/N
-- means N shouts. Clamping at 1/max_shouts_to_comply is what guarantees that
-- however defiant a civilian is, the configured number of shouts always works.
local function compliance_of(appraisal, persona, cfg)
	local spread = U.clamp(cfg and cfg.compliance_spread, 0, 1)
	local fear = U.clamp(appraisal and appraisal.fear, 0, 1)

	local mul = 1 + trait(persona, "compliance") * spread + fear * D.FEAR_COMPLIANCE * spread

	local max_shouts = U.clamp(cfg and cfg.max_shouts_to_comply, 1, 4)
	return U.clamp(mul, 1 / max_shouts, D.MAX_COMPLIANCE_MUL)
end

-- When this civilian runs for an exit, relative to vanilla's own timer.
--
-- `resolve` is drawn symmetrically about zero (see mind/persona.lua), so this shift
-- is symmetric too: it widens the spread of departure times without moving the mean.
-- The number of civilians still available as hostages at any moment is therefore
-- unchanged on average, which is what keeps lever 4 from being a balance change.
local function evac_shift_of(persona, cfg)
	local spread = U.num(cfg and cfg.evac_delay_spread_s, 0)
	if spread <= 0 then return 0 end
	return trait(persona, "resolve") * spread
end

-- The decision. Reads only; nothing it is handed is modified.
function D.decide(appraisal, persona, cfg)
	local hesitation = hesitation_of(appraisal, persona, cfg)

	-- Both delays are a fraction of a configured ceiling, and the fraction is in
	-- [0, 1] by construction -- so neither can be negative and neither can exceed
	-- its cap. Invariants I1 and I2 hold here, once, for both levers.
	local react_cap = U.clamp(cfg and cfg.react_delay_max_s, 0, 60)
	local report_cap = U.clamp(cfg and cfg.report_delay_max_s, 0, 60)

	return {
		react_delay_s = hesitation * react_cap,
		report_delay_s = hesitation * report_cap,
		evac_shift_s = evac_shift_of(persona, cfg),
		compliance_mul = compliance_of(appraisal, persona, cfg),
	}
end
