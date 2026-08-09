-- Enhanced Police AI :: assault pacing
--
-- Pacing here means synchronisation, not restraint. Vanilla's squads each decide
-- alone, so a flanking element typically arrives long after the frontal push has
-- already been beaten back -- two manoeuvres that would have worked together
-- failing one after the other. This module decides *when* a manoeuvre commits so
-- that converging squads arrive as one.
--
-- The lever is vanilla's own dwell test. A squad may push once it has been in
-- place longer than a threshold (groupaistatebesiege.lua:3073 and :3116): 15
-- seconds normally, 4 when drama is low. The mod chooses a dwell inside exactly
-- that range according to aggression and how the assault is going, and back-dates
-- a committing squad's in_place_t so vanilla's own test passes.
--
-- The range is the boundary. Nothing here ever asks for a dwell shorter than
-- vanilla's own fastest, so squads move decisively but never faster than the game
-- already allows them to.
--
-- Pure: no engine access, no clock of its own, no randomness.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local P = {}
EPA.pacing = P

-- Vanilla's own two thresholds, and therefore the mod's whole operating range
-- (groupaistatebesiege.lua:3073 and :3116).
P.VANILLA_MIN_DWELL = 4
P.VANILLA_MAX_DWELL = 15

-- The dwell vanilla's own push test requires: `self._t - group.in_place_t > 15`.
-- A back-date has to clear this to have any effect at all; the first version
-- wrote t-(dwell+1), which at every shipped preset was under it, so the lever
-- did nothing except -- when a squad had genuinely held longer -- move its dwell
-- FORWARD and cancel the charge vanilla was about to make.
P.VANILLA_PUSH_DWELL = 15

-- How far a back-dated in_place_t may be moved into the past. Domain safety (I4),
-- not balance: a wildly old timestamp would trip other vanilla comparisons that
-- read the same field.
P.MAX_BACKDATE = 30

-- Aggression as the pacing sees it: the configured dial, and nothing else. An
-- earlier version added a per-assault "adaptation" term here; the audit showed its
-- outcome signal was always true, so it was a constant offset pretending to be
-- feedback. Removed rather than faked.
function P.effective_aggression(config, session)
	return U.clamp(U.num(config.get("aggression"), 0.7), 0, 1)
end

-- Seconds a squad must have been in place before it commits. Interpolated across
-- vanilla's own range: maximum aggression gives vanilla's fastest, minimum gives
-- vanilla's most patient.
function P.required_dwell(config, session)
	return U.lerp(P.VANILLA_MAX_DWELL, P.VANILLA_MIN_DWELL, P.effective_aggression(config, session))
end

-- Has this squad settled long enough to commit? A squad still moving (no
-- in_place_t) is not waiting for permission and is left alone.
function P.may_commit(group, snap, config, session)
	local in_place_t = U.num(group and group.in_place_t, nil)
	if in_place_t == nil then return false end
	local t = U.num(snap and snap.t, 0)
	return t - in_place_t >= P.required_dwell(config, session)
end

-- The in_place_t to write so that vanilla's own push test passes on this tick.
-- One second past vanilla's threshold, not past the mod's -- the mod's dwell
-- decides WHEN a squad is allowed to commit; this decides what has to be written
-- for vanilla to act on it.
--
-- `current` is the squad's existing in_place_t. The write only ever moves the
-- value backwards: a squad that has genuinely held longer than this already
-- satisfies every vanilla threshold, and shortening its dwell would cancel the
-- charge branch at :3073 rather than enable anything.
function P.commit_in_place_t(t, current, config, session)
	t = U.num(t, 0)
	local target = U.clamp(t - (P.VANILLA_PUSH_DWELL + 1), t - P.MAX_BACKDATE, t)
	current = U.num(current, nil)
	if current ~= nil and current <= target then return nil end
	return target
end

return P
