-- Stacker And Collector :: what the patch actually does to the game
--
-- These run the mod's patched tweak data through the vanilla PlayerManager
-- equipment functions, transcribed into tests/support/mock_game.lua from
-- lib/managers/playermanager.lua. That is the point of this file: it shows the
-- claimed behaviour falling out of the real algorithm, not out of a restatement
-- of what we think the algorithm does.

local mock = _G.__SNC_mock
local T = _G.__SNC_T

local function scenario(patched)
	local tweak = mock.tweak_data()
	local SNC = mock.fresh(tweak)

	if patched then
		SNC.patch:apply_all(tweak)
	end

	return SNC, tweak, mock.player_manager(tweak)
end

-- One world pickup of `name`, exactly as SpecialEquipmentInteractionExt does it:
-- the gate first, then the grant.
local function pick_up(pm, name)
	if not pm:can_pickup_equipment(name) then
		return false
	end

	pm:add_special({
		name = name
	})

	return true
end

-- --------------------------------------------------------------- the baseline

T.test("vanilla: a second keycard is silently discarded", function()
	local _, _, pm = scenario(false)

	T.truthy(pick_up(pm, "bank_manager_key"))
	T.eq(pm:count("bank_manager_key"), 1)
	T.falsy(pick_up(pm, "bank_manager_key"), "the interaction refuses")
	T.eq(pm:count("bank_manager_key"), 1)
end)

-- ------------------------------------------------------------------ collecting

T.test("patched: keycards stack", function()
	local _, _, pm = scenario(true)

	for _ = 1, 5 do
		T.truthy(pick_up(pm, "bank_manager_key"))
	end

	T.eq(pm:count("bank_manager_key"), 5)
end)

T.test("patched: the pickup gate stays open while under the cap", function()
	local _, _, pm = scenario(true)

	for _ = 1, 20 do
		pick_up(pm, "planks")
	end

	T.eq(pm:count("planks"), 20)
	T.truthy(pm:can_pickup_equipment("planks"), "still room")
end)

T.test("patched: the cap is a real ceiling", function()
	local SNC, tweak, pm = scenario(false)

	SNC.config:set("stack_cap", 3)
	SNC.patch:apply_all(tweak)

	for _ = 1, 10 do
		pick_up(pm, "planks")
	end

	T.eq(pm:count("planks"), 3, "collection stops at the cap")
	T.falsy(pm:can_pickup_equipment("planks"), "and the interaction says so")
end)

T.test("patched: the first pickup grants one, not a stack", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "bank_manager_key")
	T.eq(pm:count("bank_manager_key"), 1, "a keycard on the floor is still one keycard")
end)

T.test("patched: an item that grants several at a time still grants several", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "c4")
	T.eq(pm:count("c4"), 4, "quantity is untouched, so a C4 pickup is still four")
	pick_up(pm, "c4")
	T.eq(pm:count("c4"), 8, "and now they accumulate past the vanilla four")
end)

-- ------------------------------------------------------------------ consuming

T.test("patched: mission scripts consume exactly one at a time", function()
	local _, _, pm = scenario(true)

	for _ = 1, 4 do
		pick_up(pm, "planks")
	end

	pm:remove_special("planks")
	T.eq(pm:count("planks"), 3)
	pm:remove_special("planks")
	T.eq(pm:count("planks"), 2)
end)

T.test("patched: the item is dropped from the inventory only at zero", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "planks")
	pick_up(pm, "planks")
	pm:remove_special("planks")
	T.truthy(pm:has_special_equipment("planks"), "one left, so still held")
	pm:remove_special("planks")
	T.falsy(pm:has_special_equipment("planks"), "and gone at zero")
	T.eq(pm.removed[1], "planks", "with the removal broadcast exactly once")
	T.eq(#pm.removed, 1)
end)

T.test("patched: consuming an item nobody holds does nothing", function()
	local _, _, pm = scenario(true)

	pm:remove_special("planks")
	T.eq(pm:count("planks"), 0)
	T.eq(#pm.removed, 0)
end)

T.test("patched: every change to the stack is synced exactly once", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "planks")
	pick_up(pm, "planks")
	pick_up(pm, "planks")
	pm:remove_special("planks")

	T.eq(#pm.synced, 4, "three pickups and one consumption")
	T.eq(pm.synced[1].amount, 1)
	T.eq(pm.synced[2].amount, 2)
	T.eq(pm.synced[3].amount, 3)
	T.eq(pm.synced[4].amount, 2)
end)

T.test("patched: the HUD count tracks the stack", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "planks")
	pick_up(pm, "planks")
	T.eq(pm.hud.planks, 2)
	pm:remove_special("planks")
	T.eq(pm.hud.planks, 1)
	pm:remove_special("planks")
	T.nil_(pm.hud.planks, "and the icon goes away with the last one")
end)

-- ---------------------------------------------------------------- player rules

T.test("patched: a rule held by an item lasts until the last one is spent", function()
	local _, _, pm = scenario(true)

	pick_up(pm, "gold")
	pick_up(pm, "gold")
	T.eq(pm.rules.no_run, true)
	pm:remove_special("gold")
	T.eq(pm.rules.no_run, true, "still carrying gold")
	pm:remove_special("gold")
	T.eq(pm.rules.no_run, false, "and released with the last bar")
end)

-- ------------------------------------------------------------------- transfers

T.test("patched: an incoming transfer is not clipped to transfer_quantity", function()
	local _, _, pm = scenario(true)

	-- What PlayerManager:transfer_special_equipment sends to a surviving peer.
	pm:add_special({
		name = "bank_manager_key",
		amount = 3,
		transfer = true
	})
	pm:add_special({
		name = "bank_manager_key",
		amount = 6,
		transfer = true
	})
	T.eq(pm:count("bank_manager_key"), 9, "nine keys arrived and nine were kept")
end)

T.test("vanilla: the same transfer is clipped, and the surplus is lost", function()
	local _, _, pm = scenario(false)

	pm:add_special({
		name = "bank_manager_key",
		amount = 3,
		transfer = true
	})
	pm:add_special({
		name = "bank_manager_key",
		amount = 6,
		transfer = true
	})
	-- Without a max_quantity to widen it, the ceiling is transfer_quantity (4),
	-- so five of the nine keys evaporate on the way across.
	T.eq(pm:count("bank_manager_key"), 4, "clipped to transfer_quantity")
end)

-- ------------------------------------------------------ the Cook Off regression

T.test("vanilla: the ingredient pickup will not even offer itself", function()
	local _, tweak, pm = scenario(false)
	local pickup = mock.interaction(tweak, "caustic_soda")

	T.truthy(pickup:can_select(pm), "nothing held yet")
	pm:add_special({
		name = "caustic_soda"
	})
	T.falsy(pickup:can_select(pm), "the prompt disappears once you hold one")
end)

T.test("vanilla: raising capacity alone does not help, because the gate is earlier", function()
	local SNC, tweak, pm = scenario(false)

	-- Capacity only; leave the interaction gate in place.
	SNC.config:set("unblock_repeat_pickups", false)
	SNC.patch:apply_all(tweak)

	local pickup = mock.interaction(tweak, "caustic_soda")

	pm:add_special({
		name = "caustic_soda"
	})
	T.truthy(pm:can_pickup_equipment("caustic_soda"), "there is room for another")
	T.falsy(pickup:can_select(pm), "but the interaction still never appears")
end)

T.test("patched: Cook Off ingredients stack", function()
	local _, tweak, pm = scenario(true)
	local pickup = mock.interaction(tweak, "caustic_soda")

	for _ = 1, 6 do
		T.truthy(pickup:can_select(pm), "the prompt keeps coming back")
		pick_up(pm, "caustic_soda")
	end

	T.eq(pm:count("caustic_soda"), 6)
end)

T.test("patched: wood stacks", function()
	local _, tweak, pm = scenario(true)
	local pickup = mock.interaction(tweak, "stash_planks_pickup")

	for _ = 1, 6 do
		T.truthy(pickup:can_select(pm))
		pick_up(pm, "planks")
	end

	T.eq(pm:count("planks"), 6)
end)

T.test("patched: the cap still gates the pickup once the gate is open", function()
	local SNC, tweak, pm = scenario(false)

	SNC.config:set("stack_cap", 2)
	SNC.patch:apply_all(tweak)

	local pickup = mock.interaction(tweak, "caustic_soda")

	for _ = 1, 5 do
		pick_up(pm, "caustic_soda")
	end

	T.eq(pm:count("caustic_soda"), 2, "capacity is now the real limit")
	T.truthy(pickup:can_select(pm), "the prompt shows")
	T.falsy(pm:can_pickup_equipment("caustic_soda"), "and the pickup refuses on capacity")
end)

T.test("patched: ingredients are still consumed one at a time", function()
	local _, _, pm = scenario(true)

	for _ = 1, 3 do
		pick_up(pm, "caustic_soda")
	end

	pm:remove_special("caustic_soda")
	T.eq(pm:count("caustic_soda"), 2, "the cooker takes one")
	pm:remove_special("caustic_soda")
	pm:remove_special("caustic_soda")
	T.falsy(pm:has_special_equipment("caustic_soda"), "and the last one empties the slot")
end)

T.test("patched: a genuine cross-item block still blocks", function()
	local _, tweak, pm = scenario(true)
	local lift = mock.interaction(tweak, "bex_take_cupprint")

	pm:add_special({
		name = "fingerprint"
	})
	T.falsy(lift:can_select(pm), "you cannot lift the same print twice")
end)

-- ------------------------------------------------------------------ exclusions

T.test("cable ties keep their vanilla ceiling", function()
	local _, _, pm = scenario(true)

	for _ = 1, 20 do
		pm:add_special({
			name = "cable_tie"
		})
	end

	T.eq(pm:count("cable_tie"), 10, "the skill-driven maximum still applies")
end)

T.test("an exclusive pickup group still admits only one member", function()
	local _, _, pm = scenario(true)

	T.truthy(pick_up(pm, "barcode_downtown"))
	T.falsy(pm:can_pickup_equipment("barcode_brickell"), "the group rule survives the patch")
end)

T.test("turning the group rule off lets the group stack", function()
	local SNC, tweak, pm = scenario(false)

	SNC.config:set("respect_pickup_groups", false)
	SNC.patch:apply_all(tweak)
	T.truthy(pick_up(pm, "barcode_downtown"))
	T.truthy(pm:can_pickup_equipment("barcode_brickell"))
end)

T.test("player attributes are unaffected", function()
	local _, _, pm = scenario(true)

	pm:add_special({
		name = "body_armor"
	})
	pm:add_special({
		name = "body_armor"
	})
	T.truthy(pm:has_special_equipment("body_armor"), "still a flag")
	T.eq(pm:count("body_armor"), 1, "and still just set, not counted")
end)

-- -------------------------------------------------------------------- boundary

T.test("documented boundary: an equipment bag still tops you up to its quantity", function()
	local _, tweak, pm = scenario(true)

	-- MultipleEquipmentBagInteractionExt:interact (interactionext.lua:1570)
	-- sizes its handout from `quantity`, not `max_quantity`, and this mod does
	-- not touch `quantity`. So a C4 bag refills you to four rather than to the
	-- cap. C4 is not a one-per-slot item, so this is outside what the mod set
	-- out to change -- but it is a real edge and worth pinning down.
	local function take_from_bag(name)
		local per_take = tweak.equipments.specials[name].quantity or 1
		local held = pm:has_special_equipment(name)
		local wanted = held and per_take - held.amount or per_take

		if wanted > 0 then
			pm:add_special({
				name = name,
				amount = wanted
			})
		end

		return wanted
	end

	T.eq(take_from_bag("c4"), 4)
	T.eq(pm:count("c4"), 4)
	T.eq(take_from_bag("c4"), 0, "a bag will not push you past its own quantity")
	T.eq(pm:count("c4"), 4)
end)
