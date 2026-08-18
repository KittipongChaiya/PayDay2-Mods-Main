-- Objective Intelligence Highlight :: pickup detection

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("classify/interaction.lua")
	return OIH
end

local function is_pickup(evidence)
	return _G.ObjectiveIntel.classify_interaction.is_pickup(evidence)
end

T.test("a carryable loot bag is a pickup", function()
	fresh()
	-- Shadow Raid's money, weapons, coke and armour are all carryables. Their
	-- tweak (money_wrap) declares no equipment field at all -- only a blocked
	-- hint -- so CarryData is the sole evidence, and it is what
	-- CarryInteractionExt itself reads to decide whether you can take the bag.
	T.truthy(is_pickup({
		carry_id = "money",
		tweak = { text_id = "debug_interact_money_wrap_take_money", blocked_hint = "carry_block" },
	}), "loot is collectible")
end)

T.test("an extension that grants equipment marks a pickup", function()
	fresh()
	-- tweak_data.interaction.pickup_keycard carries no marker at all: no
	-- special_equipment_block, no special_equipment. The only evidence is
	-- SpecialEquipmentInteractionExt._special_equipment, which is the field
	-- apply_item_pickup reads to decide what to hand the player.
	T.truthy(is_pickup({
		grants_equipment = "keycard",
		tweak = { text_id = "hud_int_pickup_keycard", blocked_hint = "full_keycard" },
	}), "the engine's own answer to what interacting gives you")
end)

T.test("special_equipment_block marks a pickup", function()
	fresh()
	-- Shape taken from tweak_data.interaction.pickup_boards.
	T.truthy(is_pickup({ tweak = {
		text_id = "hud_int_hold_pickup_boards",
		special_equipment_block = "boards",
		start_active = false,
	} }), "the field vanilla uses to stop a second pickup identifies a collectible")
end)

T.test("a chain that grants equipment or a carryable marks a pickup", function()
	fresh()
	T.truthy(is_pickup({ kinds = { equipment = true } }), "ElementEquipment chain")
	T.truthy(is_pickup({ kinds = { carry = true } }), "ElementCarry chain")
end)

T.test("the four sources are independent, which is what a client relies on", function()
	fresh()
	-- On a client an interaction may resolve to no mission element at all, so no
	-- source may depend on another being present.
	T.truthy(is_pickup({ carry_id = "coke" }), "carry data alone")
	T.truthy(is_pickup({ grants_equipment = "keycard" }), "granted equipment alone")
	T.truthy(is_pickup({ tweak = { special_equipment_block = "boards" } }), "tweak alone")
	T.truthy(is_pickup({ kinds = { carry = true } }), "chain alone")
end)

T.test("empty or malformed evidence is not read as a pickup", function()
	fresh()
	-- The engine stores nil rather than "" for an unset value, but a stale or odd
	-- value must not be read as evidence either.
	T.falsy(is_pickup({ carry_id = "" }), "empty carry id")
	T.falsy(is_pickup({ carry_id = 5 }), "non-string carry id")
	T.falsy(is_pickup({ grants_equipment = "" }), "empty granted equipment")
	T.falsy(is_pickup({ grants_equipment = 5 }), "non-string granted equipment")
	T.falsy(is_pickup({ tweak = { special_equipment_block = 5 } }), "non-string block")
end)

T.test("a use-site is not a pickup", function()
	fresh()
	-- tweak_data.interaction.stash_planks: needs planks, consumes them, gives
	-- nothing back. It is an objective target, categorised by what its chain
	-- achieves -- not a collectible.
	T.falsy(is_pickup({
		tweak = { special_equipment = "planks", equipment_consume = true },
		kinds = { objective = true },
	}), "spending an item is not collecting one")
end)

T.test("an ordinary interaction is not a pickup", function()
	fresh()
	T.falsy(is_pickup({
		tweak = { text_id = "hud_int_hold_open_door" },
		kinds = { objective = true },
	}), "no pickup evidence")
end)

T.test("missing or malformed evidence is not a pickup rather than fatal", function()
	fresh()
	T.falsy(is_pickup(nil), "nil evidence")
	T.falsy(is_pickup("string"), "wrong type")
	T.falsy(is_pickup({ tweak = "nonsense", kinds = 42 }), "wrong field types")
end)
