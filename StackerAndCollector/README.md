# Stacker And Collector

Carry more than one of every mission pickup in PAYDAY 2.

Keycards, planks, thermite, gas, saw blades, chemicals, tools, evidence — the items that normally occupy a single inventory slot and refuse to let you take a second one. This mod lifts that limit. The items are still spent one at a time by the mission scripts that need them, still sync to the rest of the crew, and still show a live count on the HUD.

Requires **SuperBLT**.

---

## Install

Drop the `StackerAndCollector` folder into `PAYDAY 2/mods/`. That's it — it works out of the box on default settings, host or client.

---

## What it actually changes

The game limits you to one of something in **two independent places**, and both have to give way.

### 1. The pickup refuses to appear

This is the one that catches most items. `tweak_data.interaction.caustic_soda.special_equipment_block = "caustic_soda"` (`interactiontweakdata.lua:246`) means "don't offer this pickup while the player already holds caustic soda", and `BaseInteractionExt:can_select` (`interactionext.lua:248`) drops the prompt entirely — so capacity is never even consulted. The Cook Off ingredients, planks and boards are all gated here.

Of the 67 uses of `special_equipment_block` in the vanilla tables, **66 are a pickup refusing a second copy of what it gives** — a stack limit wearing a different hat. The mod clears those and leaves the rest, using a test that reads off the data rather than a list of names: an entry qualifies only if it demands no equipment of its own (no `special_equipment`, no `possible_special_equipment`), which makes it a pickup rather than a use, and only if every name it blocks on is an item the mod actually stacks.

Against the real tables that clears 61 gates and keeps 6: `bex_take_cupprint` (needs `tape`, blocks `fingerprint` — real mission logic, and requiring equipment is what excludes it) and the five Miami barcode entries (an exclusive group, preserved by default). Note that `muriatic_acid` blocks on `acid` — the names differ, so nothing here can rely on them matching.

### 2. The item has nowhere to go

The other half. It is not a rule the game enforces anywhere — it is what happens when an equipment definition carries neither a `quantity` nor a `max_quantity`. In `lib/managers/playermanager.lua`:

- **:4762** — the first pickup stores `amount = nil`, because the expression that computes it is gated on `equipment.quantity`.
- **:4708** — every *later* pickup hits `if equipment.max_quantity or equipment.quantity or …` and falls through to a bare `return`. The item is silently discarded.
- **:4833** — `_can_pickup_special_equipment` is gated on that same nil amount and returns `false`, so `SpecialEquipmentInteractionExt:_interact_blocked` refuses the prompt in the first place.

So the whole mod is: give every carriable item the two fields it is missing.

```lua
spec.quantity     = spec.quantity or 1                    -- only if absent
spec.max_quantity = math.max(spec.max_quantity or 0, cap)
```

`add_special`, `can_pickup_equipment`, `remove_special`, the custody and drop-out transfer and the HUD all read those same two fields, so they start stacking with no further changes. **Consumption needed no patch at all** — `remove_special` (`:4867`) already decrements by exactly one and syncs each step; it just never got the chance, because nothing could hold more than one.

Two things the mod deliberately does *not* do:

- **It never overwrites an existing `quantity`.** For a C4 bag, `MultipleEquipmentBagInteractionExt:interact` (`interactionext.lua:1570`) reads `.quantity or 1` as *how much to hand over per interaction*. Raising it would empty the bag in one press.
- **It never uses the `-1` "unlimited" sentinel.** `remove_special` skips its decrement when the amount is `-1` (`:4876`), so items would never be spent. A large finite cap is precisely what makes one-at-a-time consumption work.

### A side effect worth knowing about

Setting `max_quantity` also repairs a vanilla item-loss path. When a player leaves mid-heist, `transfer_special_equipment` (`:3966`) tries to redistribute their items and sizes its safety net from `max_quantity or quantity` — which for these items was `nil`, so the net never opened. With the field present, a departing player's stack now finds its way to the rest of the crew instead of evaporating.

---

## Which items

Nothing is hardcoded. An item is treated as a carriable pickup when some interaction in `tweak_data.interaction` names it — as the equipment it gives, requires, or refuses to hand you a second copy of. That is exactly what "an item the game moves through an interaction" means, so the list stays correct for DLC heists and for items other mods add. (The block field matters here: for a few items, `crowbar_stack` among them, it is the only place the interaction tables mention them at all.)

Three groups are held back:

| Held back | Why |
|---|---|
| Player attributes (`body_armor`, `intimidation`, `thick_skin`, `toolset`, …) | They live in the same table but are skill flags, not objects. |
| Cable ties | A skill-driven resource with its own HUD widget, its own sync message and its own quantity path in `PlayerManager`. Opt in with **Include Cable Ties**. |
| Exclusive groups (the Miami barcodes) | `shares_pickup_with` is the game saying "one out of this group" — mission design, not a stack limit. Opt out with **Keep Exclusive Item Groups**. |

Items whose name lives in a level's unit data rather than in the interaction tables — the engine sets those through `SpecialEquipmentInteractionExt:set_give_special_equipment` — cannot be found by that sweep. They are picked up lazily instead, the first time the game asks about them, via pre-hooks on `PlayerManager:add_special` and `PlayerManager:can_pickup_equipment`. Between them, every route by which an item can be granted or gated is covered. Nothing polls.

---

## Settings

Mod options → **Stacker And Collector**. Changes take effect immediately; no restart.

| Setting | Default | Meaning |
|---|---|---|
| Enabled | on | Turning it off restores the vanilla values exactly, live. |
| Maximum Stack Size | 100 | How many of one item you may hold. |
| Allow Repeat Pickups | on | Let a pickup offer itself again while you already hold one. This is what makes most items stack at all; with it off you keep the raised capacity but are back to carrying one of most things. |
| Keep Exclusive Item Groups | on | Preserve "one out of this group" rules. |
| Include Cable Ties | off | Raise the cable tie limit too. |
| Transfer Full Stacks | off | Let a whole stack move at once on custody/drop-out instead of the per-teammate cap. |
| Log Level | 0 (off) | 1 errors · 2 warnings · 3 info · 4 debug. Debug lists every item patched and every one skipped. |

### Why the default cap is 100, not infinity

Equipment amounts travel between players over the `sync_equipment_possession` RPC, whose argument width is defined engine-side and is not visible from the Lua source. 100 is roughly ten times the largest stack the base game ever uses and sits well inside any plausible encoding, so it is effectively unlimited in play while staying provably safe on the wire. The slider goes to 999 and the setting accepts up to 9999 if you want to push it; above 100 is untested against the network layer.

---

## Compatibility

- **No base game file is modified.** Everything is a SuperBLT hook.
- **Everything chains.** `PostHook` and `PreHook` append to SuperBLT's per-function hook list, so other mods hooking the same three functions keep working, in any load order.
- **One global.** Everything lives under `StackerAndCollector`; a test asserts the mod adds no other global.
- **Additive against other equipment mods.** `max_quantity` is raised, never lowered — a mod that already set a higher ceiling keeps it.
- **Every class and method is feature-detected.** Anything missing from a future build is skipped and logged, never fatal.

### Multiplayer

Host and client both run the vanilla code paths unchanged, and every change to a stack syncs exactly once, so a mismatched crew degrades gracefully rather than desyncing: a player without the mod simply cannot pick up a second item, and sees the correct count for players who can.

---

## Known boundary

An **equipment bag** (the C4 bags on some heists) tops you up to its own `quantity`, not to the stack cap, because `MultipleEquipmentBagInteractionExt` sizes its handout from that field and the mod does not touch it. C4 is not a one-per-slot item — it already stacks to four in vanilla — so this is outside what the mod set out to change. It is pinned down by a test so it cannot drift silently.

---

## Development

```bash
python tests/run.py              # 105 tests
python tests/run.py --coverage   # ...with a per-file line coverage report
luajit tests/run_tests.lua       # native LuaJIT, from the mod directory
```

The behavioural suite runs the mod's patched tweak data through the **vanilla** `PlayerManager` equipment functions, transcribed verbatim from `lib/managers/playermanager.lua` into `tests/support/mock_game.lua`. The tests therefore demonstrate the claimed behaviour falling out of the real algorithm rather than out of a restatement of it — including the vanilla baselines they are contrasted against.

```
lua/init.lua      namespace, module load order, one-time guard
lua/log.lua       leveled logger, silent by default
lua/config.lua    settings: one spec table drives defaults, validation, menu
lua/catalog.lua   which specials are carriable pickups
lua/patch.lua     the tweak-data mutation, with capture/restore
lua/hooks.lua     the three chained game hooks
lua/boot.lua      hook entry point (attached at two load points)
lua/menu.lua      options page + localization
```
