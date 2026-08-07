-- Stacker And Collector :: which specials are carriable pickups
--
-- tweak_data.equipments.specials mixes two unrelated things: objects you pick up
-- in the world (keycards, planks, thermite...) and player attributes granted by
-- skills and perks (body_armor, intimidation...), which merely reuse the same
-- table as a flag store. Only the first kind may be stacked.
--
-- The set is derived from data, never hardcoded: an entry is a carriable pickup
-- if some interaction in tweak_data.interaction names it as the equipment it
-- gives or requires. That is exactly what "an item the game hands you through an
-- interaction" means, so the list stays correct for DLC heists and for items
-- added by other mods.

local SNC = _G.StackerAndCollector

SNC.catalog = SNC.catalog or {}
local Catalog = SNC.catalog

-- Player attributes, not objects. None of these is named by any interaction, so
-- the static sweep already skips them; this set guards the lazy path, where the
-- name arrives straight from a PlayerManager:add_special call and skills grant
-- their markers through exactly that function.
Catalog.ATTRIBUTES = {
	body_armor = true,
	thick_skin = true,
	bleed_out_increase = true,
	intimidation = true,
	extra_start_out_ammo = true,
	extra_cable_tie = true,
	toolset = true
}

-- Equipment references in the interaction tables come as either a single name or
-- a list of them; every field that can name equipment accepts both.
local function add_names(target, value)
	if type(value) == "string" then
		target[value] = true
	elseif type(value) == "table" then
		for _, name in pairs(value) do
			if type(name) == "string" then
				target[name] = true
			end
		end
	end
end

local function specials_of(tweak)
	local equipments = tweak and tweak.equipments
	local specials = equipments and equipments.specials

	return type(specials) == "table" and specials or nil
end

Catalog.specials_of = specials_of

-- True when `name` is a world pickup this mod is allowed to stack. Cheap enough
-- to call on every pickup check.
function Catalog:is_carriable(name, tweak)
	if type(name) ~= "string" or name == "" then
		return false
	end

	if self.ATTRIBUTES[name] then
		return false
	end

	local specials = specials_of(tweak or rawget(_G, "tweak_data"))
	local spec = specials and specials[name]

	if type(spec) ~= "table" then
		-- Covers the "nothing" sentinel some interactions carry, and any name a
		-- mission script invents that has no equipment definition behind it.
		return false
	end

	-- Cable ties get their own HUD widget, their own sync message and their own
	-- skill-driven quantity in PlayerManager (the is_cable_tie branch). They are
	-- a resource rather than a mission item, so they stay vanilla unless asked
	-- for explicitly.
	if name == "cable_tie" and not SNC.config:get("include_cable_ties") then
		return false
	end

	-- shares_pickup_with is the game expressing "you may only hold one out of
	-- this group" -- the Miami barcodes. That is mission design, not a stack
	-- limit, so by default we leave the group rule intact.
	if spec.shares_pickup_with and SNC.config:get("respect_pickup_groups") then
		return false
	end

	return true
end

-- Every equipment name referenced by an interaction, as a set. All three fields
-- count: special_equipment_block names an item too, and for a handful of items
-- (crowbar_stack among them) it is the only place the interaction tables mention
-- them at all.
function Catalog:interaction_names(tweak)
	local names = {}
	local interactions = tweak and tweak.interaction

	if type(interactions) ~= "table" then
		return names
	end

	for _, entry in pairs(interactions) do
		if type(entry) == "table" then
			add_names(names, entry.special_equipment)
			add_names(names, entry.possible_special_equipment)
			add_names(names, entry.special_equipment_block)
		end
	end

	return names
end

function Catalog:_all_carriable(blockers, tweak)
	if not next(blockers) then
		return false
	end

	for name in pairs(blockers) do
		if not self:is_carriable(name, tweak) then
			return false
		end
	end

	return true
end

-- Interactions that refuse to run while you already hold the thing they hand
-- out. This -- not the equipment capacity -- is how the game usually enforces
-- one-per-slot: BaseInteractionExt:can_select (interactionext.lua:248) drops the
-- prompt entirely, so capacity is never even consulted. 66 of the 67 uses of
-- special_equipment_block in the vanilla tables are this.
--
-- An entry qualifies when it demands no equipment of its own -- no
-- special_equipment, no possible_special_equipment -- which makes it a pickup
-- rather than a use, so a block on equipment can only mean "you already have
-- one". The single exception in the vanilla data, bex_take_cupprint, needs tape
-- and blocks on fingerprint; requiring equipment is exactly what excludes it.
--
-- Every blocker must also be an item this mod stacks. That keeps the two halves
-- consistent: a group left exclusive on purpose (the barcodes) keeps its gate.
function Catalog:repeat_pickup_blocks(tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	local entries = {}
	local interactions = tweak and tweak.interaction

	if type(interactions) ~= "table" then
		return entries
	end

	for key, entry in pairs(interactions) do
		if type(entry) == "table" and entry.special_equipment_block ~= nil and entry.special_equipment == nil and entry.possible_special_equipment == nil then
			local blockers = {}

			add_names(blockers, entry.special_equipment_block)

			if self:_all_carriable(blockers, tweak) then
				entries[key] = entry
			end
		end
	end

	return entries
end

-- The names to patch up front: referenced by an interaction and carriable.
function Catalog:carriable_names(tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	local names = {}

	for name in pairs(self:interaction_names(tweak)) do
		if self:is_carriable(name, tweak) then
			names[name] = true
		end
	end

	return names
end
