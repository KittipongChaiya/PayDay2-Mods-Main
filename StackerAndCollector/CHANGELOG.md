# Changelog

## 1.1.0

Fixes the mod not working for most items. Reported against Cook Off, where
neither the chemical ingredients nor the wood would stack.

The capacity patch in 1.0.0 was only half the story. The game limits you to one
of something in two independent places, and 1.0.0 only lifted the second:

  * `tweak_data.interaction.caustic_soda.special_equipment_block =
    "caustic_soda"` (interactiontweakdata.lua:246) tells
    BaseInteractionExt:can_select (interactionext.lua:248) not to offer the
    pickup at all while the player already holds one. The prompt never appears,
    so the raised capacity is never consulted.
  * 66 of the 67 uses of special_equipment_block in the vanilla tables are this
    -- a pickup refusing a second copy of what it gives. It is the game's
    primary one-per-slot mechanism, and 1.0.0 deliberately left it alone on the
    reading that special_equipment_block meant cross-item exclusivity. That
    reading was wrong for all but one of them.

The mod now clears those gates as well, chosen from the data rather than from a
list of names: an entry qualifies only when it demands no equipment of its own
-- no special_equipment, no possible_special_equipment, which makes it a pickup
rather than a use -- and when every name it blocks on is an item the mod
actually stacks. Against the real tables that clears 61 gates and keeps 6:
bex_take_cupprint, which needs tape and blocks on fingerprint, and the five
Miami barcode entries, whose exclusive group is preserved by default. Note that
muriatic_acid blocks on `acid`, so nothing here can rely on the two names
matching.

  * The carriable-item sweep now also reads special_equipment_block, which for
    a few items (crowbar_stack) is the only place the interaction tables name
    them at all.
  * New setting, Allow Repeat Pickups, on by default. Turning it off keeps the
    raised capacity but restores the vanilla gating.
  * Gates are captured before being cleared, so disabling the mod or changing a
    setting puts them back exactly.

Tests: 105 passing (up from 86), 88.9% line coverage. The new cases include the
Cook Off regression itself and a vanilla baseline showing that raising capacity
alone changes nothing, because the gate is earlier.

## 1.0.0

First release.

- Lifts the one-per-slot limit on carriable mission items — keycards, planks, thermite, gas, saw blades, chemicals, tools, evidence and everything else the game hands out through an interaction.
- Items are consumed one at a time by mission scripts, exactly as before; consumption needed no patch, because `PlayerManager:remove_special` already decremented and synced correctly and simply never had a stack to work on.
- Implemented as a tweak-data patch driven by three chained SuperBLT hooks: a post-hook on `TweakData:init` for the bulk sweep, and pre-hooks on `PlayerManager:add_special` and `PlayerManager:can_pickup_equipment` for items whose names live in a level's unit data. No base game file is modified and nothing polls.
- The carriable set is derived from `tweak_data.interaction` rather than hardcoded, so it covers DLC heists and items added by other mods. Player attributes, cable ties and exclusive pickup groups are held back, the latter two configurably.
- Raising `max_quantity` also repairs a vanilla item-loss path: the drop-out redistribution safety net in `PlayerManager:transfer_special_equipment` sizes itself from that field, which was previously `nil` for these items.
- Options page with live-applying settings, including a stack cap that can be lowered as well as raised, and a full restore of the vanilla values when disabled.
- Optional debug logging, silent by default.
- 86 tests, 88.6% line coverage. The behavioural suite runs against the vanilla `PlayerManager` equipment functions transcribed from the game source.

### Known boundary

Equipment bags (C4 bags) still top you up to their own `quantity` rather than to the stack cap, because `MultipleEquipmentBagInteractionExt` sizes its handout from that field and this mod deliberately leaves it alone. C4 is not a one-per-slot item, so this falls outside the mod's scope; a test pins the behaviour down.
