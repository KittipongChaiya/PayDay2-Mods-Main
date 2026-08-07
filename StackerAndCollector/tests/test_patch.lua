-- Stacker And Collector :: the tweak-data mutation

local mock = _G.__SNC_mock
local T = _G.__SNC_T

local function fresh()
	local tweak = mock.tweak_data()
	local SNC = mock.fresh(tweak)

	return SNC, tweak, tweak.equipments.specials
end

T.test("an item with no quantity gains both fields", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	T.eq(specials.bank_manager_key.quantity, 1, "one granted per pickup, as before")
	T.eq(specials.bank_manager_key.max_quantity, 100, "and now a ceiling to stack toward")
end)

T.test("an existing quantity is never overwritten", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	T.eq(specials.c4.quantity, 4, "a C4 bag still hands over four at a time")
	T.eq(specials.c4.max_quantity, 100)
end)

T.test("max_quantity is raised, never lowered", function()
	local SNC, tweak, specials = fresh()

	specials.planks.max_quantity = 500
	SNC.config:set("stack_cap", 100)
	SNC.patch:apply_all(tweak)
	T.eq(specials.planks.max_quantity, 500, "another mod's higher ceiling survives")
end)

T.test("applying twice changes nothing further", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)

	local quantity = specials.bank_manager_key.quantity
	local max = specials.bank_manager_key.max_quantity

	SNC.patch:apply_all(tweak)
	SNC.patch:apply_all(tweak)
	T.eq(specials.bank_manager_key.quantity, quantity)
	T.eq(specials.bank_manager_key.max_quantity, max)
end)

T.test("excluded entries are left untouched", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	T.nil_(specials.body_armor.quantity, "attributes stay as the game left them")
	T.nil_(specials.body_armor.max_quantity)
	T.eq(specials.cable_tie.max_quantity, 10, "cable ties keep their vanilla ceiling")
	T.nil_(specials.barcode_downtown.max_quantity, "exclusive group untouched")
end)

T.test("transfer_quantity is left alone by default", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	T.eq(specials.bank_manager_key.transfer_quantity, 4)
	T.nil_(specials.gold.transfer_quantity, "and stays absent where it was absent")
end)

T.test("transfer_full_stack raises transfer_quantity to the cap", function()
	local SNC, tweak, specials = fresh()

	SNC.config:set("transfer_full_stack", true)
	SNC.patch:apply_all(tweak)
	T.eq(specials.bank_manager_key.transfer_quantity, 100)
end)

T.test("nothing is patched while disabled", function()
	local SNC, tweak, specials = fresh()

	SNC.config:set("enabled", false)
	T.eq(SNC.patch:apply_all(tweak), 0)
	T.nil_(specials.bank_manager_key.max_quantity)
end)

T.test("restore puts the vanilla values back exactly", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	SNC.patch:restore(tweak)
	T.nil_(specials.bank_manager_key.quantity)
	T.nil_(specials.bank_manager_key.max_quantity)
	T.eq(specials.bank_manager_key.transfer_quantity, 4)
	T.eq(specials.c4.quantity, 4, "an item that always had a quantity keeps it")
	T.nil_(specials.c4.max_quantity)
end)

T.test("lowering the cap takes effect, because reconfigure works from the originals", function()
	local SNC, tweak, specials = fresh()

	SNC.config:set("stack_cap", 500)
	T.eq(specials.bank_manager_key.max_quantity, 500)
	SNC.config:set("stack_cap", 30)
	T.eq(specials.bank_manager_key.max_quantity, 30, "not stuck at the previous, higher value")
end)

T.test("disabling at runtime restores, re-enabling re-applies", function()
	local SNC, tweak, specials = fresh()

	SNC.patch:apply_all(tweak)
	SNC.config:set("enabled", false)
	T.nil_(specials.bank_manager_key.max_quantity, "vanilla again")
	SNC.config:set("enabled", true)
	T.eq(specials.bank_manager_key.max_quantity, 100)
end)

T.test("repeat-pickup gates are cleared", function()
	local SNC, tweak = fresh()

	SNC.patch:apply_all(tweak)
	T.nil_(tweak.interaction.caustic_soda.special_equipment_block)
	T.nil_(tweak.interaction.stash_planks_pickup.special_equipment_block)
end)

T.test("gates that are real mission logic are kept", function()
	local SNC, tweak = fresh()

	SNC.patch:apply_all(tweak)
	T.eq(tweak.interaction.bex_take_cupprint.special_equipment_block, "fingerprint")
	T.truthy(tweak.interaction.pku_barcode_downtown.special_equipment_block, "the exclusive group is untouched")
end)

T.test("restore puts the gates back", function()
	local SNC, tweak = fresh()

	SNC.patch:apply_all(tweak)
	SNC.patch:restore(tweak)
	T.eq(tweak.interaction.caustic_soda.special_equipment_block, "caustic_soda")
	T.eq(tweak.interaction.stash_planks_pickup.special_equipment_block, "planks")
end)

T.test("clearing the gates can be turned off on its own", function()
	local SNC, tweak = fresh()

	SNC.config:set("unblock_repeat_pickups", false)
	SNC.patch:apply_all(tweak)
	T.eq(tweak.interaction.caustic_soda.special_equipment_block, "caustic_soda", "gate kept")
	T.eq(tweak.equipments.specials.caustic_soda.max_quantity, 100, "capacity still raised")
end)

T.test("disabling the mod puts the gates back too", function()
	local SNC, tweak = fresh()

	SNC.patch:apply_all(tweak)
	SNC.config:set("enabled", false)
	T.eq(tweak.interaction.caustic_soda.special_equipment_block, "caustic_soda")
	SNC.config:set("enabled", true)
	T.nil_(tweak.interaction.caustic_soda.special_equipment_block)
end)

T.test("opening up an exclusive group opens its gate too", function()
	local SNC, tweak = fresh()

	SNC.patch:apply_all(tweak)
	T.truthy(tweak.interaction.pku_barcode_downtown.special_equipment_block, "kept by default")
	SNC.config:set("respect_pickup_groups", false)
	T.nil_(tweak.interaction.pku_barcode_downtown.special_equipment_block, "and released with the group")
end)

T.test("clearing the gates twice is harmless", function()
	local SNC, tweak = fresh()

	local _, first = SNC.patch:apply_all(tweak)
	local _, second = SNC.patch:apply_all(tweak)

	T.eq(second, first, "the count is stable, not doubled")
	SNC.patch:restore(tweak)
	T.eq(tweak.interaction.caustic_soda.special_equipment_block, "caustic_soda", "and the original survived both passes")
end)

T.test("ensure patches a name the static sweep never saw", function()
	local SNC, tweak, specials = fresh()

	-- An item that exists as equipment but is named only by the level's unit
	-- data, so no interaction refers to it.
	specials.heist_specific_key = {
		icon = "equipment_generic_key",
		sync_possession = true
	}
	SNC.patch:apply_all(tweak)
	T.nil_(specials.heist_specific_key.max_quantity, "not reachable statically")
	T.truthy(SNC.patch:ensure("heist_specific_key"))
	T.eq(specials.heist_specific_key.max_quantity, 100)
end)

T.test("ensure refuses attributes and remembers the answer", function()
	local SNC, tweak, specials = fresh()

	T.falsy(SNC.patch:ensure("body_armor"))
	T.nil_(specials.body_armor.max_quantity)
	T.truthy(SNC.patch._skipped.body_armor, "the miss is cached, so skills cost one lookup")
end)

T.test("ensure does not cache a miss while tweak data is still absent", function()
	local SNC = fresh()

	_G.tweak_data = nil
	T.falsy(SNC.patch:ensure("planks"))
	T.nil_(SNC.patch._skipped.planks, "planks must still be patchable once data exists")
end)

T.test("ensure tolerates junk", function()
	local SNC = fresh()

	T.falsy(SNC.patch:ensure(nil))
	T.falsy(SNC.patch:ensure(42))
	T.falsy(SNC.patch:ensure(""))
end)

T.test("apply survives malformed tweak data", function()
	local SNC = fresh()

	T.eq(SNC.patch:apply_all({}), 0)
	T.eq(SNC.patch:apply_all({
		equipments = {
			specials = "not a table"
		}
	}), 0)
	T.falsy(SNC.patch:apply("planks", {}))
end)

T.test("a non-numeric vanilla value is replaced rather than compared against", function()
	local SNC, tweak, specials = fresh()

	specials.planks.max_quantity = "surprise"
	SNC.patch:apply_all(tweak)
	T.eq(specials.planks.max_quantity, 100, "math.max is never handed a string")
end)
