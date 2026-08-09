-- Enhanced Team AI (loud) :: focus fire and burst discipline
--
-- Pure. Two behaviours, both of which vanilla lacks:
--
--   Concentration -- the crew converges on one target instead of three bots
--   each plinking at a different cop. Three rifles on one enemy kills it three
--   times faster, which removes its damage output three times sooner. This is
--   the single largest effective-DPS change in the mod, and it costs nothing:
--   no bot shoots faster or straighter, they just stop spreading fire.
--
--   Hysteresis -- a bot does not abandon a target mid-burst for a marginally
--   better one. Vanilla re-picks freely every detection cycle, which is why
--   bots visibly stutter between targets and waste the spin-up on every one.
--
-- The hysteresis has an override, because "never interrupt" would be worse than
-- the problem: a Bulldozer walking through the door must not have to wait out a
-- burst timer.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util

local F = {}

-- How much preference full concentration adds to the crew's chosen focus. Sized
-- against the danger spread in analysis/threat_score: enough to pull a bot off
-- an equivalent target, not enough to pull it off something far more dangerous.
F.CONCENTRATION_BONUS = 70

-- How much better a new target must be to break an active switch cooldown.
F.OVERRIDE_MARGIN = 80

local function find(entries, key)
	for _, entry in ipairs(entries) do
		if entry.key == key then return entry end
	end
	return nil
end

-- Returns { [bot_key] = { key = threat_key, switched_t = t } }.
function F.assign(matrix, bots, opts)
	opts = opts or {}
	local concentration = opts.concentration or 0
	local cooldown = opts.cooldown or 0
	local previous = opts.previous or {}
	local crew_focus = opts.crew_focus
	local t = opts.t or 0

	local out = {}

	for _, bot in ipairs(bots) do
		local entries = matrix[bot.key]
		if entries and #entries > 0 then
			-- Concentration is applied as a bonus on the crew focus, not as a
			-- command: a bot that cannot see or reach it still picks its own best.
			local best, best_value
			for _, entry in ipairs(entries) do
				local value = entry.preference
				if crew_focus and entry.key == crew_focus then
					value = value + concentration * F.CONCENTRATION_BONUS
				end
				if not best_value
					or value > best_value
					or (value == best_value and tostring(entry.key) < tostring(best.key))
				then
					best, best_value = entry, value
				end
			end

			local prev = previous[bot.key]
			local held = prev and find(entries, prev.key)

			-- Hold the current target if the cooldown is still running and the
			-- new pick is not decisively better. A target that has died or gone
			-- out of the picture is not in `entries`, so it can never be held.
			if held and prev and (t - (prev.switched_t or 0)) < cooldown then
				local held_value = held.preference
				if crew_focus and held.key == crew_focus then
					held_value = held_value + concentration * F.CONCENTRATION_BONUS
				end
				if best_value - held_value < F.OVERRIDE_MARGIN then
					best, best_value = held, held_value
				end
			end

			local unchanged = prev and prev.key == best.key
			out[bot.key] = {
				key = best.key,
				preference = best.preference,
				switched_t = unchanged and prev.switched_t or t,
			}
		end
	end

	return out
end

if ETAL then ETAL.focus_fire = F end

return F
