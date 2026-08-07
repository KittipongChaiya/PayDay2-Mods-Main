-- Stacker And Collector :: the patch
--
-- The one-per-slot limit is not a rule the game enforces; it is what happens
-- when an equipment definition carries neither `quantity` nor `max_quantity`.
-- In lib/managers/playermanager.lua:
--
--   :4762  the first pickup stores amount = nil, because the expression that
--          computes it is gated on equipment.quantity
--   :4708  every later pickup hits `if equipment.max_quantity or
--          equipment.quantity or ...` and falls through to a bare return, so
--          the item is silently dropped
--   :4833  _can_pickup_special_equipment is gated on that same nil amount and
--          returns false, so SpecialEquipmentInteractionExt:_interact_blocked
--          refuses the prompt in the first place
--
-- So the entire fix is to give every carriable special the two fields it is
-- missing. add_special, can_pickup_equipment, remove_special, the custody and
-- drop-out transfer and the HUD all read those same fields, so they start
-- stacking with no further changes -- and remove_special (:4867) already
-- decrements by exactly one and syncs each step, which is why consumption needs
-- no patch at all.
--
-- Two things this deliberately does NOT do:
--
--   * It never overwrites an existing `quantity`. For a C4 bag,
--     MultipleEquipmentBagInteractionExt:interact (interactionext.lua:1570)
--     reads `.quantity or 1` as how much to take per interaction; raising it
--     would empty the bag in one press. Left alone, repeated interactions
--     accumulate past the vanilla four, which is the point.
--   * It never uses the -1 "unlimited" sentinel. remove_special skips the
--     decrement when amount is -1 (:4876), so items would never be spent. A
--     large finite cap is what makes one-at-a-time consumption work.

local SNC = _G.StackerAndCollector
local Log = SNC.log
local specials_of = SNC.catalog.specials_of

SNC.patch = SNC.patch or {}
local Patch = SNC.patch

-- name -> the vanilla values, captured before the first write so the patch can
-- be lifted again (settings change, mod disabled) without guessing.
Patch._original = Patch._original or {}
Patch._patched = Patch._patched or {}
-- Names checked once and found not to be carriable. Keeps the lazy path O(1)
-- for the skill markers that flow through add_special on every spawn.
Patch._skipped = Patch._skipped or {}
-- interaction key -> the special_equipment_block it had before we cleared it.
Patch._original_blocks = Patch._original_blocks or {}
Patch._announced = Patch._announced or ""

local function number_or(value, fallback)
	return type(value) == "number" and value or fallback
end

function Patch:_capture(name, spec)
	local original = self._original[name]

	if original then
		return original
	end

	original = {
		quantity = spec.quantity,
		max_quantity = spec.max_quantity,
		transfer_quantity = spec.transfer_quantity
	}
	self._original[name] = original

	return original
end

-- Writes the patched fields from the captured vanilla values, so applying twice
-- (or applying after a cap change) is idempotent rather than cumulative.
function Patch:_write(name, spec)
	local original = self:_capture(name, spec)
	local cap = SNC.config:get("stack_cap")

	spec.quantity = number_or(original.quantity, 1)
	spec.max_quantity = math.max(number_or(original.max_quantity, 0), cap)

	if SNC.config:get("transfer_full_stack") then
		spec.transfer_quantity = math.max(number_or(original.transfer_quantity, 0), cap)
	else
		spec.transfer_quantity = original.transfer_quantity
	end
end

-- Patch a single equipment definition. Returns true if it is now patched.
function Patch:apply(name, tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	local specials = specials_of(tweak)
	local spec = specials and specials[name]

	if type(spec) ~= "table" then
		return false
	end

	if not SNC.catalog:is_carriable(name, tweak) then
		return false
	end

	-- The only place this mod writes to a table it does not own.
	local ok, err = pcall(self._write, self, name, spec)

	if not ok then
		Log:error("could not patch '%s': %s", tostring(name), tostring(err))

		return false
	end

	if not self._patched[name] then
		self._patched[name] = true

		Log:debug("stacking '%s' (quantity %s, max %s)", name, tostring(spec.quantity), tostring(spec.max_quantity))
	end

	return true
end

-- Raising the capacity is only half the job. Most one-per-slot items are gated
-- earlier than that, by an interaction that refuses to offer itself while you
-- hold what it gives (see Catalog:repeat_pickup_blocks). Clear that gate for the
-- items we stack, and remember what was there so it can be put back.
function Patch:_apply_unblocks(tweak)
	if not SNC.config:get("unblock_repeat_pickups") then
		return 0
	end

	for key, entry in pairs(SNC.catalog:repeat_pickup_blocks(tweak)) do
		self._original_blocks[key] = entry.special_equipment_block
		entry.special_equipment_block = nil

		Log:debug("interaction '%s' will now offer itself again", key)
	end

	local count = 0

	for _ in pairs(self._original_blocks) do
		count = count + 1
	end

	return count
end

-- Patch everything the catalog can see up front. Called from the TweakData:init
-- post-hook, and again on any settings change.
function Patch:apply_all(tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	if not SNC.config:get("enabled") then
		return 0
	end

	if not specials_of(tweak) then
		return 0
	end

	local count = 0

	for name in pairs(SNC.catalog:carriable_names(tweak)) do
		if self:apply(name, tweak) then
			count = count + 1
		end
	end

	-- After the items, so the gate is only opened for things that can now stack.
	local unblocked = self:_apply_unblocks(tweak)
	local signature = count .. "/" .. unblocked

	if count > 0 and signature ~= self._announced then
		self._announced = signature

		Log:info("stack limit lifted on %d carriable item%s (cap %d), %d repeat-pickup gate%s opened", count, count == 1 and "" or "s", SNC.config:get("stack_cap"), unblocked, unblocked == 1 and "" or "s")
	end

	return count, unblocked
end

-- The lazy path, driven from the two PlayerManager pre-hooks. Covers items whose
-- name lives in the level's unit data rather than in tweak_data.interaction --
-- SpecialEquipmentInteractionExt:set_give_special_equipment (interactionext.lua
-- :2738) is called by the engine from that data, so those names cannot be known
-- statically. One table lookup once the answer is known; no polling.
function Patch:ensure(name)
	if type(name) ~= "string" then
		return false
	end

	if self._patched[name] or self._skipped[name] then
		return false
	end

	if not SNC.config:get("enabled") then
		return false
	end

	local tweak = rawget(_G, "tweak_data")

	if not specials_of(tweak) then
		-- Tweak data is not built yet. Do not remember this as a miss: the same
		-- name will very likely be asked for again once it is.
		return false
	end

	if self:apply(name, tweak) then
		return true
	end

	self._skipped[name] = true

	return false
end

-- Put every touched definition back exactly as the game had it.
function Patch:restore(tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	local specials = specials_of(tweak)

	if specials then
		for name, original in pairs(self._original) do
			local spec = specials[name]

			if type(spec) == "table" then
				spec.quantity = original.quantity
				spec.max_quantity = original.max_quantity
				spec.transfer_quantity = original.transfer_quantity
			end
		end
	end

	local interactions = tweak and tweak.interaction

	if type(interactions) == "table" then
		for key, block in pairs(self._original_blocks) do
			local entry = interactions[key]

			if type(entry) == "table" then
				entry.special_equipment_block = block
			end
		end
	end

	self._original = {}
	self._patched = {}
	self._skipped = {}
	self._original_blocks = {}
	self._announced = ""
end

-- Restore, then re-apply from the vanilla values under the current settings.
-- Going through the originals is what lets the cap be lowered as well as raised.
function Patch:reconfigure(tweak)
	tweak = tweak or rawget(_G, "tweak_data")

	self:restore(tweak)

	if SNC.config:get("enabled") then
		self:apply_all(tweak)
	end
end
