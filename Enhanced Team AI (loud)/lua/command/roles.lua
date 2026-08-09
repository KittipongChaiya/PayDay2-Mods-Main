-- Enhanced Team AI (loud) :: role assignment
--
-- Pure. Decides what each bot is FOR this tick, which is what stops three bots
-- doing the same thing. Roles are advisory: nothing here moves a bot, and a bot
-- with no role behaves exactly like vanilla.
--
-- A hurt bot is never sent wide: survival instinct outranks tactics, which is
-- also what a human would do.
--
-- There is deliberately no "rescuer" role. Reviving is already handled by the
-- engine: TeamAILogicDisabled._register_revive_SO (teamailogicdisabled.lua:238)
-- publishes a revive special objective the moment a bot goes down, and
-- PlayerBleedOut._register_revive_SO (:276) does the same for a downed player.
-- Both carry the nav_seg, act variant, duration, followup objective and
-- cancellation callbacks that make a revive actually work. Nominating our own
-- rescuer on top of that would duplicate a working system with a worse one.
-- What this mod contributes to a revive is cover fire -- see the downed-teammate
-- bonus in analysis/threat_score.lua.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local Geo = ETAL.geometry

local R = {}

R.ANCHOR = "anchor"    -- hold an angle, use cover, shoot the focus
R.FLANKER = "flanker"  -- take a different angle on the focus
R.DOWNED = "downed"    -- on the floor; not deciding anything

-- Below this a bot stays with the crew rather than going wide alone.
R.FLANK_MIN_HEALTH = 0.5

-- A flank needs somebody left holding the original angle.
R.FLANK_MIN_HEALTHY_BOTS = 2

local function healthy(bot)
	return not bot.downed and (bot.health or 1) >= R.FLANK_MIN_HEALTH
end

-- The bot furthest from the crew's centre is the one already closest to a
-- different angle, so it has least distance to travel to make the flank real.
local function pick_flanker(candidates)
	local cx, cy = 0, 0
	for _, bot in ipairs(candidates) do
		cx, cy = cx + bot.pos.x, cy + bot.pos.y
	end
	local centre = { x = cx / #candidates, y = cy / #candidates, z = 0 }

	local best, best_dis
	for _, bot in ipairs(candidates) do
		local d = Geo.flat_dist(bot.pos, centre)
		if not best_dis
			or d > best_dis
			or (d == best_dis and tostring(bot.key) < tostring(best.key))
		then
			best, best_dis = bot, d
		end
	end
	return best
end

-- Returns { [bot_key] = role }.
function R.assign(bots, threats, opts)
	opts = opts or {}
	local roles = {}

	local available = {}
	for _, bot in ipairs(bots) do
		if bot.downed then
			roles[bot.key] = R.DOWNED
		else
			roles[bot.key] = R.ANCHOR
			available[#available + 1] = bot
		end
	end

	if opts.allow_flanking and #threats > 0 then
		local eligible = {}
		for _, bot in ipairs(available) do
			if healthy(bot) then
				eligible[#eligible + 1] = bot
			end
		end
		if #eligible >= R.FLANK_MIN_HEALTHY_BOTS then
			local flanker = pick_flanker(eligible)
			if flanker then roles[flanker.key] = R.FLANKER end
		end
	end

	return roles
end

if ETAL then ETAL.roles = R end

return R
