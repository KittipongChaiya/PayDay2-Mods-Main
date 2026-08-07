-- Stacker And Collector :: carriable-item derivation

local mock = _G.__SNC_mock
local T = _G.__SNC_T

local function fresh()
	local tweak = mock.tweak_data()

	return mock.fresh(tweak), tweak
end

T.test("interaction names are collected from both fields", function()
	local SNC, tweak = fresh()
	local names = SNC.catalog:interaction_names(tweak)

	T.truthy(names.bank_manager_key, "from special_equipment")
	T.truthy(names.barcode_brickell, "from possible_special_equipment")
end)

T.test("blockers name items too, and are collected", function()
	local SNC = fresh()

	-- Some items -- crowbar_stack in the real tables -- are named only by a
	-- special_equipment_block, so ignoring that field would lose them.
	local only_blocker = {
		interaction = {
			door = {
				special_equipment_block = "crowbar_stack"
			},
			group = {
				special_equipment_block = {
					"a",
					"b"
				}
			}
		}
	}
	local names = SNC.catalog:interaction_names(only_blocker)

	T.truthy(names.crowbar_stack)
	T.truthy(names.a)
	T.truthy(names.b, "list form is handled as well as string form")
end)

T.test("a pickup that refuses a repeat of what it gives is selected", function()
	local SNC, tweak = fresh()
	local entries = SNC.catalog:repeat_pickup_blocks(tweak)

	T.truthy(entries.caustic_soda, "the Cook Off ingredient gate")
	T.truthy(entries.stash_planks_pickup, "and the plank gate")
end)

T.test("a block on an interaction that needs equipment is left alone", function()
	local SNC, tweak = fresh()
	local entries = SNC.catalog:repeat_pickup_blocks(tweak)

	-- bex_take_cupprint needs tape and blocks on fingerprint: real mission
	-- logic, and requiring equipment is what tells it apart.
	T.nil_(entries.bex_take_cupprint)
end)

T.test("an exclusive group keeps its gate while the group is preserved", function()
	local SNC, tweak = fresh()

	T.nil_(SNC.catalog:repeat_pickup_blocks(tweak).pku_barcode_downtown)
	-- Written straight to settings: this is a test of the predicate, and
	-- config:set would re-run the patch and clear the very gate being asked
	-- about. The wiring is covered in test_patch.
	SNC.config.settings.respect_pickup_groups = false
	T.truthy(SNC.catalog:repeat_pickup_blocks(tweak).pku_barcode_downtown, "and loses it when the group is opened up")
end)

T.test("a block naming something unstackable is left alone", function()
	local SNC, tweak = fresh()

	tweak.interaction.armor_bag = {
		special_equipment_block = "body_armor"
	}
	T.nil_(SNC.catalog:repeat_pickup_blocks(tweak).armor_bag)
end)

T.test("malformed interaction data yields no gates", function()
	local SNC = fresh()

	T.nil_(next(SNC.catalog:repeat_pickup_blocks({})))
	T.nil_(next(SNC.catalog:repeat_pickup_blocks({
		interaction = "not a table"
	})))
end)

T.test("missing or malformed tweak data yields an empty set", function()
	local SNC = fresh()

	T.nil_(next(SNC.catalog:interaction_names(nil)))
	T.nil_(next(SNC.catalog:interaction_names({})))
	T.nil_(next(SNC.catalog:interaction_names({
		interaction = "not a table"
	})))
end)

T.test("world pickups are carriable", function()
	local SNC, tweak = fresh()

	T.truthy(SNC.catalog:is_carriable("bank_manager_key", tweak))
	T.truthy(SNC.catalog:is_carriable("planks", tweak))
	T.truthy(SNC.catalog:is_carriable("c4", tweak))
	T.truthy(SNC.catalog:is_carriable("gold", tweak), "an item with a player rule is still an item")
end)

T.test("player attributes are not carriable", function()
	local SNC, tweak = fresh()

	T.falsy(SNC.catalog:is_carriable("body_armor", tweak))
	T.falsy(SNC.catalog:is_carriable("toolset", tweak))
end)

T.test("names with no equipment definition are not carriable", function()
	local SNC, tweak = fresh()

	T.falsy(SNC.catalog:is_carriable("nothing", tweak), "the sentinel some interactions carry")
	T.falsy(SNC.catalog:is_carriable("", tweak))
	T.falsy(SNC.catalog:is_carriable(nil, tweak))
	T.falsy(SNC.catalog:is_carriable(42, tweak))
end)

T.test("cable ties are excluded by default and opt-in", function()
	local SNC, tweak = fresh()

	T.falsy(SNC.catalog:is_carriable("cable_tie", tweak))
	SNC.config:set("include_cable_ties", true)
	T.truthy(SNC.catalog:is_carriable("cable_tie", tweak))
end)

T.test("exclusive pickup groups are preserved by default and opt-out", function()
	local SNC, tweak = fresh()

	T.falsy(SNC.catalog:is_carriable("barcode_downtown", tweak))
	SNC.config:set("respect_pickup_groups", false)
	T.truthy(SNC.catalog:is_carriable("barcode_downtown", tweak))
end)

T.test("the patch set is the intersection of referenced and carriable", function()
	local SNC, tweak = fresh()
	local names = SNC.catalog:carriable_names(tweak)

	T.truthy(names.bank_manager_key)
	T.truthy(names.planks)
	T.truthy(names.c4)
	T.truthy(names.gold)
	T.nil_(names.cable_tie, "excluded by default")
	T.nil_(names.barcode_downtown, "exclusive group preserved")
	T.nil_(names.nothing, "no definition behind it")
	T.nil_(names.body_armor, "an attribute, and never referenced by an interaction")
end)
