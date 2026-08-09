-- Enhanced Team AI (loud) :: targeting adapter  [seam S1]
--
--   TeamAILogicIdle._get_priority_attention(data, attention_objects, reaction_func, ...)
--
-- The most valuable seam in the game for this mod, and the safest. It is the
-- single point where a bot decides what to shoot, it is called from all four
-- team-AI logic states -- idle, assault, travel, disabled -- and it is used by
-- NOTHING ELSE: the police run CopLogicIdle._get_priority_attention, a different
-- function on a different table. Patching this touches bots and only bots.
--
-- What this wrapper does: call vanilla, then, if the commander has named a
-- target that this bot can legitimately engage, return that instead.
--
-- What it may never do, each with a test:
--   * return an attention object the engine did not offer in this very call
--     (the engine would then hold a record it has no state for)
--   * return an unidentified or non-hostile contact (civilians, hostages)
--   * raise the reaction value -- we choose targets, we do not make bots angrier
--   * invent a priority slot outside the engine's own 1-7 vocabulary
--   * cost more than a table lookup

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log

local P = {}

-- Vanilla's slot vocabulary, from TeamAILogicIdle._get_priority_attention:
--   1-5   visible, most to least urgent
--   6-7   not visible
--   11-22 anything whose reaction is below REACT_COMBAT, promoted by the rule
--         at teamailogicidle.lua:1058
--
-- Callers branch on `slot > 3` -- teamailogicassault.lua:171 uses it to mark an
-- objective as called, and :183 to allow a turn to intimidate -- so a chosen
-- target has to land in the band vanilla would have put it in, including that
-- third band. Returning 2 for what vanilla would have scored 17 silently
-- disables both of those behaviours.
P.SLOT_CHOSEN_VISIBLE = 2
P.SLOT_CHOSEN_UNSEEN = 6

-- The reaction the engine would assign this bot for this contact.
--
-- NOT `attention.reaction` and NOT `attention.settings.reaction`: vanilla runs
-- every candidate through reaction_func (teamailogicidle.lua:1007), which is
-- TeamAILogicBase._chk_reaction_to_attention_object by default, and that clamps
-- to REACT_SURPRISED for a cool bot and to REACT_SHOOT for one that cannot move
-- (teamailogicbase.lua:103-108). Returning the unclamped value would push a cool
-- or pinned bot into a combat logic state the engine had deliberately kept it
-- out of -- and TeamAILogicBase._set_attention_obj writes the value back onto
-- the attention record, so the error would compound tick over tick.
local function engine_reaction(data, attention, reaction_func)
	local fn = reaction_func or (_G.TeamAILogicBase and TeamAILogicBase._chk_reaction_to_attention_object)
	if not fn then return attention.reaction end

	local stationary = false
	if _G.CopLogicAttack and CopLogicAttack._can_move then
		stationary = not CopLogicAttack._can_move(data)
	end

	local ok, reaction = pcall(fn, data, attention, stationary)
	if not ok or type(reaction) ~= "number" then return attention.reaction end
	return reaction
end

-- teamailogicidle.lua:1058, applied to our chosen target's base slot.
local function promote_for_reaction(slot, reaction)
	local combat = (_G.AIAttentionObject and AIAttentionObject.REACT_COMBAT) or 12
	if reaction and reaction < combat then
		return 10 + slot + math.max(0, combat - reaction)
	end
	return slot
end

local function hostile_enough(attention)
	local floor = (_G.AIAttentionObject and AIAttentionObject.REACT_AIM) or 7
	return (attention.reaction or 0) >= floor
end

-- Is this a target we are allowed to hand back?
local function eligible(attention)
	return type(attention) == "table"
		and attention.identified
		and attention.is_person
		and hostile_enough(attention)
		and U.alive_unit(attention.unit)
end

function P.wrap(original)
	return function(data, attention_objects, reaction_func, ...)
		local vanilla_attention, vanilla_slot, vanilla_reaction =
			original(data, attention_objects, reaction_func, ...)

		-- One boolean each. This is the whole cost when the mod is idle.
		local gate = ETAL.gate
		if not (gate and gate:is_open()) then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		local config = ETAL.config
		if config and not config:get("targeting") then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		local unit = data and data.unit
		if not unit then return vanilla_attention, vanilla_slot, vanilla_reaction end

		local advice = ETAL.blackboard:advice(unit:key(), data.t)
		if not advice or not advice.focus_key then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		-- Agreeing with the engine means changing nothing, including the slot.
		if vanilla_attention and vanilla_attention.u_key == advice.focus_key then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		-- The chosen target must be in THIS call's table. A plan one tick out of
		-- date naming a cop the bot no longer perceives falls through to vanilla.
		local chosen = attention_objects and attention_objects[advice.focus_key]
		if not chosen or not eligible(chosen) then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		-- The reaction the engine itself would assign, clamps included.
		local reaction = engine_reaction(data, chosen, reaction_func)

		-- A contact the engine would not have engaged is not one we may promote.
		-- Vanilla's own exit test (teamailogicidle.lua:571) uses REACT_SCARED as
		-- the floor for entering a combat state; below that, defer.
		local scared = (_G.AIAttentionObject and AIAttentionObject.REACT_SCARED) or 6
		if reaction < scared then
			return vanilla_attention, vanilla_slot, vanilla_reaction
		end

		local slot = promote_for_reaction(
			chosen.verified and P.SLOT_CHOSEN_VISIBLE or P.SLOT_CHOSEN_UNSEEN,
			reaction
		)

		if L then
			L:trace(L.SUB.tactics, "redirect %s -> %s", tostring(unit:key()), tostring(advice.focus_key))
		end

		return chosen, slot, reaction
	end
end

-- Declare the seam. Nothing is written to the engine until the first alarm.
function P.register()
	local patch = ETAL.patch
	if not patch then return false end
	return patch:register("TeamAILogicIdle", "_get_priority_attention", P.wrap)
end

if ETAL then ETAL.priority = P end
P.register()

return P
