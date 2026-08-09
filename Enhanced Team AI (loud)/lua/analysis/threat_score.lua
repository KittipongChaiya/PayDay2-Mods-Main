-- Enhanced Team AI (loud) :: threat scoring
--
-- Pure. No engine, no managers, no side effects -- which is why it can be unit
-- tested exhaustively and why it costs nothing to run twice.
--
-- The doctrine: rank by how fast something can hurt the crew, not by how close
-- it is. Vanilla ranks primarily on distance, which is why bots shoot the
-- nearest patrolman while a Bulldozer walks through the door behind him.
--
-- Every weight below is a named constant with a stated reason. None of them
-- change what a bot is capable of -- only which of the things it can already
-- see and already shoot it decides to shoot first.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local Geo = ETAL.geometry

local S = {}

-- Proximity. Falls off smoothly rather than as raw distance, so that "twice as
-- far" is not "half as important" -- an enemy at 200 and one at 400 are both
-- simply close.
S.PROXIMITY_WEIGHT = 100
S.PROXIMITY_SCALE = 600 -- centimetres; the engine's unit

-- A special can end a player far faster than a patrolman. Identified by
-- char_tweak.priority_shout -- see world/threats.lua for why that field and not
-- is_very_dangerous.
S.SPECIAL_BONUS = 90

-- On top of the above, for the two the engine singles out with
-- `is_very_dangerous` (coplogicbase.lua:795): a Taser or a Cloaker takes a
-- player out of the fight by itself, without needing to win a damage race.
S.VERY_DANGEROUS_BONUS = 35

-- Something actively shooting at us is, by definition, hurting us fastest.
S.DAMAGE_BONUS = 70
S.DAMAGE_DECAY = 6 -- seconds; past this a hit tells us nothing current

-- Something that has alerted recently is engaged with the crew.
S.ALERT_BONUS = 25
S.ALERT_DECAY = 5

-- Vanilla already marks specials with a shout. A marked target is one the crew
-- has effectively agreed on, so agreeing with it costs nothing and keeps the
-- mod's decisions legible to the player.
S.MARK_BONUS = 30
S.MARK_DECAY = 8

-- An enemy nobody currently has eyes on cannot be engaged effectively.
S.UNVERIFIED_PENALTY = 45

-- Shooting a shield head-on wastes the burst. It is still a threat -- it is
-- pushing a line forward -- so this is a penalty, not an exclusion.
S.SHIELD_PENALTY = 35

-- Protection: a threat standing over a teammate is worse than the same threat
-- standing in an empty room.
S.PROTECT_PLAYER_BONUS = 55
S.PROTECT_DOWNED_BONUS = 65

local function decayed(bonus, event_t, now, window)
	if not event_t or not now then return 0 end
	local age = now - event_t
	if age < 0 or age >= window then return 0 end
	return bonus * (1 - age / window)
end

-- Highest bonus earned from any teammate this threat is standing near. Summing
-- over teammates would make a crowd of bots matter more than the danger itself.
local function protection_bonus(threat, context)
	local radius = context.protect_radius or 900
	local best = 0

	for _, player in ipairs(context.players or {}) do
		if Geo.dist(threat.pos, player.pos) <= radius and S.PROTECT_PLAYER_BONUS > best then
			best = S.PROTECT_PLAYER_BONUS
		end
	end

	for _, bot in ipairs(context.bots or {}) do
		if bot.downed and Geo.dist(threat.pos, bot.pos) <= radius and S.PROTECT_DOWNED_BONUS > best then
			best = S.PROTECT_DOWNED_BONUS
		end
	end

	return best
end

function S.score(threat, context)
	context = context or {}
	local now = context.t

	local dis = threat.dis
	if type(dis) ~= "number" or dis ~= dis then dis = math.huge end
	if dis < 0 then dis = 0 end

	-- Bounded on both ends: an infinite distance contributes zero rather than a
	-- NaN, and a distance of zero cannot divide by anything.
	local proximity = S.PROXIMITY_WEIGHT * (S.PROXIMITY_SCALE / (S.PROXIMITY_SCALE + dis))
	if proximity ~= proximity then proximity = 0 end

	local total = proximity

	-- Both flags default ON. They are the player's per-behaviour switches,
	-- passed down as plain values so this file stays pure.
	local specials_matter = context.special_priority ~= false
	local suppression_matters = context.suppression_awareness ~= false

	if specials_matter then
		if threat.is_special then total = total + S.SPECIAL_BONUS end
		if threat.is_very_dangerous then total = total + S.VERY_DANGEROUS_BONUS end
	end
	if threat.is_shield then total = total - S.SHIELD_PENALTY end
	if not threat.verified then total = total - S.UNVERIFIED_PENALTY end

	-- "Who is shooting at us right now" is what suppression awareness means for
	-- a target-selection layer: the crew answers incoming fire first.
	if suppression_matters then
		total = total + decayed(S.DAMAGE_BONUS, threat.dmg_t, now, S.DAMAGE_DECAY)
		total = total + decayed(S.ALERT_BONUS, threat.alert_t, now, S.ALERT_DECAY)
	end

	if specials_matter then
		total = total + decayed(S.MARK_BONUS, threat.mark_t, now, S.MARK_DECAY)
	end
	total = total + protection_bonus(threat, context)

	if total ~= total then return 0 end
	return total
end

-- Most dangerous first. Ties break on the threat key so that two identical
-- enemies never swap places between ticks and set the whole crew re-aiming.
function S.rank(threats, context)
	local ranked = {}
	for i, threat in ipairs(threats) do
		local copy = { score = S.score(threat, context), threat = threat }
		for k, v in pairs(threat) do
			if copy[k] == nil then copy[k] = v end
		end
		ranked[i] = copy
	end

	table.sort(ranked, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return tostring(a.key) < tostring(b.key)
	end)

	return ranked
end

if ETAL then ETAL.threat_score = S end

return S
