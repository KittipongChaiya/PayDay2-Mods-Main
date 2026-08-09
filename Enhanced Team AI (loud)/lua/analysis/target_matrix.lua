-- Enhanced Team AI (loud) :: target preference matrix
--
-- Pure. Turns "how dangerous is this threat to the crew" into "how good a
-- target is this threat for THIS bot", which are different questions: the
-- Bulldozer is the crew's problem, but the bot on the far side of the map with
-- no line to it is not the one who should be shooting at it.
--
-- Three terms, in descending importance:
--   1. the crew-wide danger score (from analysis/threat_score)
--   2. how far this particular bot is from it
--   3. whether this particular bot can see it at all

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local Geo = ETAL.geometry

local M = {}

-- Distance term. Deliberately much smaller than the danger spread, so it
-- separates near-equal threats rather than overruling danger -- reverting to
-- "shoot whatever is closest" is the vanilla behaviour being replaced.
M.RANGE_WEIGHT = 40
M.RANGE_SCALE = 800

-- A threat this bot has no eyes on. Large enough to lose to any visible target,
-- small enough that it stays selectable when it is the only thing on offer.
M.UNSEEN_PENALTY = 60

-- Returns { [bot_key] = { { key, preference, threat }, ... } }, best first.
function M.build(ranked_threats, bots)
	local matrix = {}

	for _, bot in ipairs(bots) do
		local entries = {}

		if not bot.downed then
			for _, threat in ipairs(ranked_threats) do
				local dis = Geo.dist(bot.pos, threat.pos)
				local proximity = M.RANGE_WEIGHT * (M.RANGE_SCALE / (M.RANGE_SCALE + dis))
				if proximity ~= proximity then proximity = 0 end

				local preference = (threat.score or 0) + proximity

				local visible_to = threat.seen_by_keys
				if visible_to and not visible_to[bot.key] then
					preference = preference - M.UNSEEN_PENALTY
				end

				entries[#entries + 1] = {
					key = threat.key,
					preference = preference,
					threat = threat.threat or threat,
				}
			end

			table.sort(entries, function(a, b)
				if a.preference ~= b.preference then return a.preference > b.preference end
				return tostring(a.key) < tostring(b.key)
			end)
		end

		matrix[bot.key] = entries
	end

	return matrix
end

-- The single best target across the whole crew: the crew focus that
-- command/focus_fire concentrates on.
function M.crew_focus(matrix, bots)
	local best_key, best_preference
	for _, bot in ipairs(bots) do
		local entry = matrix[bot.key] and matrix[bot.key][1]
		if entry then
			if not best_preference
				or entry.preference > best_preference
				or (entry.preference == best_preference and tostring(entry.key) < tostring(best_key))
			then
				best_key, best_preference = entry.key, entry.preference
			end
		end
	end
	return best_key, best_preference
end

if ETAL then ETAL.target_matrix = M end

return M
