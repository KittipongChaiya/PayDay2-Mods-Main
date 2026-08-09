-- Enhanced Team AI (loud) :: survival cover adapter  [seam S3]
--
--   CopLogicAttack._chk_wants_to_take_cover(data, my_data)
--
-- This is the ONE seam this mod patches that the police also run. CopLogicAttack
-- is shared by every combatant in the game: cops, shields, Jokers, and the crew.
-- Patching it without a guard would silently make the enemy AI better, which is
-- the exact opposite of what this mod is for.
--
-- The guard is logic-table identity: a bot's `data.logic` is one of the tables
-- in TeamAIBrain._logics. That is cheaper than a slot-mask test and, unlike one,
-- it is correct for converted enemies -- a Joker is on the crew's side but runs
-- cop logic, so it must stay untouched.
--
-- The adapter is deliberately one-directional: it can talk a bot INTO cover that
-- vanilla would not have taken, and never out of cover that vanilla wanted.
-- Making a bot less safe than vanilla is a nerf dressed up as a tactic, and it
-- would also be the kind of change that gets a mod blamed for a failed run.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log

local Cover = {}

-- Above this advised bias the bot should be behind something. Set so that only a
-- genuinely hurt bot (see command/commander's cover_bias curve) crosses it.
Cover.BIAS_THRESHOLD = 0.75

-- Is this logic data a team AI's? Nothing happens unless we can prove it is.
function Cover.is_team_ai(data)
	local logic = data and data.logic
	if not logic then return false end

	local brain = _G.TeamAIBrain
	local logics = brain and brain._logics
    if type(logics) ~= "table" then return false end

	for _, team_logic in pairs(logics) do
		if logic == team_logic then return true end
	end
	return false
end

function Cover.wrap(original)
	return function(data, my_data, ...)
		local wants = original(data, my_data, ...)

		-- Vanilla already wants cover: nothing to add, and nothing we may remove.
		if wants then return wants end

		local gate = ETAL.gate
		if not (gate and gate:is_open()) then return wants end

		local config = ETAL.config
		if config and not config:get("cover") then return wants end

		if not Cover.is_team_ai(data) then return wants end

		local unit = data.unit
		if not unit then return wants end

		local advice = ETAL.blackboard:advice(unit:key(), data.t)
		if not advice then return wants end

		if (advice.cover_bias or 0) >= Cover.BIAS_THRESHOLD then
			if L then L:trace(L.SUB.tactics, "cover advised for %s", tostring(unit:key())) end
			return true
		end

		return wants
	end
end

function Cover.register()
	local patch = ETAL.patch
	if not patch then return false end
	return patch:register("CopLogicAttack", "_chk_wants_to_take_cover", Cover.wrap)
end

if ETAL then ETAL.cover = Cover end
Cover.register()

return Cover
