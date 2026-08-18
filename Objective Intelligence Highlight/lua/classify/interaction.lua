-- Objective Intelligence Highlight :: pickup detection
--
-- Answers one question: is this interaction something you pick up and carry away?
-- That is the whole distinction the mod needs from tweak data, because it is what
-- separates a "collectible" from an "objective target" in the final colour.
--
-- The engine has no single "this is a collectible" field. It has four, in four
-- different places, and a given pickup usually declares exactly one of them --
-- so all four are read and any one is sufficient. All are generic; none names a
-- unit or a heist.
--
--   * `carry_data():carry_id()` on the UNIT. Loot bags -- money, weapons, coke,
--     armour, artifacts -- are carryables, and this is the field
--     `CarryInteractionExt` itself reads to decide whether you can take one
--     (interactionext.lua:2225, :2241). Set from the unit's extension
--     configuration (carrydata.lua:100-107).
--
--   * `_special_equipment` on the INTERACTION EXTENSION. What
--     `SpecialEquipmentInteractionExt:apply_item_pickup` reads to decide what to
--     hand the player (interactionext.lua:2746-2754). Populated through
--     `set_give_special_equipment`, defined in Lua but never called from it.
--
--   * `special_equipment_block` on the interaction TWEAK. Vanilla sets this so a
--     prompt disappears once you already hold the item (67 entries).
--
--   * The MISSION CHAIN running ElementEquipment or ElementCarry.
--
-- Each of these was, at some point, the only thing standing between a real
-- collectible and being invisible: Cook Off's ingredients declare only the third,
-- keycards only the second, Shadow Raid's loot only the first.
--
-- An earlier version also classified "consumer" interactions (`special_equipment`
-- plus `equipment_consume` -- a place you spend a carried item) and probed whether
-- the player held the required item. Neither ever reached a decision: category
-- resolution only consulted the pickup case, and a consumer was treated exactly
-- like any other interaction. It is gone rather than left inert; a use-site is
-- already categorised correctly by what its chain achieves.

local OIH = _G.ObjectiveIntel

OIH.classify_interaction = OIH.classify_interaction or {}
local Classify = OIH.classify_interaction

local EMPTY = {}

-- `evidence` fields, every one optional:
--   carry_id          -- unit:carry_data():carry_id()
--   grants_equipment  -- interaction._special_equipment
--   tweak             -- the tweak_data.interaction entry
--   kinds             -- kind set from the reachability walk
--
-- The sources are independent rather than one falling back to another: a client
-- that could not resolve the mission element still gets a correct answer from the
-- other three, which is what keeps host and client agreeing.
function Classify.is_pickup(evidence)
	evidence = type(evidence) == "table" and evidence or EMPTY
	local tweak = type(evidence.tweak) == "table" and evidence.tweak or EMPTY
	local kinds = type(evidence.kinds) == "table" and evidence.kinds or EMPTY

	local carry_id = evidence.carry_id
	if type(carry_id) == "string" and carry_id ~= "" then return true end

	local grants = evidence.grants_equipment
	if type(grants) == "string" and grants ~= "" then return true end

	if type(tweak.special_equipment_block) == "string" then return true end
	if kinds.equipment or kinds.carry then return true end

	return false
end

return Classify
