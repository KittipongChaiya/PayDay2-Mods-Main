# Architecture

## The problem

"Highlight the objective object" sounds like it needs a database of heists. It
does not, because the game already knows the answer and states it in two places.

**Interaction state.** A mission script activates the interaction on the correct
object and deactivates it on every wrong one. That is how the base game decides
which of four computers is hackable and which Cook Off ingredient is next. Read
`interaction:active()` and the "which one is correct" problem is solved — and,
because `BaseInteractionExt:set_active` sends `interaction_set_active` to peers,
it is solved identically on a client with no networking of our own.

**Mission-element graph.** Interaction state says *which* object is live; it does
not say whether the object matters. An ATM is live too. The mission script answers
that as well: follow the element's `on_executed` chain and see whether it reaches
an objective, the end of the heist, a piece of equipment or a loot secure.

Both are properties of the heist's own data, so both work on DLC content nobody
has written an adapter for.

## Pipeline

```
Engine hooks ──▶ core/events (queued) ──▶ controller.update
                                              │
                    ┌─────────────────────────┤ (only when marked dirty)
                    ▼                         ▼
          mission/graph + reachability   classify/interaction
          mission/state (objectives)     classify/category
                    └───────────┬─────────────┘
                                ▼
                         adapters/api          (may narrow; never widen)
                                ▼
                         policy/visibility     (the exposure gate)
                                ▼
                            registry           (diff: added/removed/changed)
                                ▼
                        present/presenter
                       ┌────────┴────────┐
                       ▼                 ▼
              present/contour     present/waypoint
                       └── present/palette ──┘
```

Data flows one way. Everything left of `present/*` is pure Lua with no engine
calls, which is why the suite covers it headlessly.

## Modules

| Module | Responsibility |
|---|---|
| `const` | Categories, significant element classes, preset names, tuning |
| `log`, `core/guard` | Levelled logging; failure containment (one report per site) |
| `config` | Settings schema, validation, persistence, change notification |
| `core/events` | Bounded queue; hooks enqueue, the controller drains |
| `core/hooks` | Every engine touch point, feature-detected and chained |
| `mission/graph` | Element index: id, class, executing edges, enabling edges, dummy positions, sequence-trigger unit ids |
| `mission/reachability` | Bounded significance walk, memoised per generation |
| `mission/state` | Active/completed objective mirror |
| `classify/interaction` | Is this a pickup? Three independent sources of evidence |
| `classify/category` | The one total precedence order that yields a colour |
| `policy/visibility` | The exposure gate and the category switches |
| `registry` | Tracked target set and diffing |
| `adapters/api` | Extension point with enforced limits |
| `present/*` | Colours, outlines, HUD markers, dispatch |
| `controller` | Membership, scheduling, candidate assembly |
| `selftest` | Diagnostic report and the unresolved list |

## Decisions worth knowing

### Contour presets extend `_types` but never `indexed_types`

`ContourExt.indexed_types` is a sorted array built once at load
(`contourext.lua:176-180`). Its **positions** are the wire format for the vanilla
`sync_contour_add` / `sync_contour_remove` messages — `table.index_of` converts a
preset name into the number that goes on the network.

Appending to it would shift every index and desync contour traffic with unmodded
peers. So the mod adds its presets to `_types` only, and always calls
`ContourExt:add(preset, false, ...)`. With `sync = false` the index is never
looked up, which makes leaving the array untouched both safe and required.

`present/contour.lua` also checks the array's length across registration and logs
an error if something else changed it, so the invariant fails loudly rather than
silently.

### The presets are inert

No `fadeout`, no `flash`, no `ray_check` — so `ContourExt:_chk_update_state`
leaves the unit's contour extension update **disabled** and a highlight costs zero
per-frame work. No `material_swap_required`, so a unit without a `base` extension
is fine. No `trigger_marked_event`, so no mission `marked`/`unmarked` event fires
and nothing achievement-related is touched. And `ContourExt:save` only persists
setups that are both synced and element-owned, so ours cannot enter a savegame.

### `set_contour_override` is the base game's own escape hatch

`BaseInteractionExt:set_contour` writes `contour_color` and `contour_opacity`
straight onto a unit's materials whenever the interaction is selected, unselected
or activated — which would overwrite whatever `ContourExt` put there.

The base game defines `set_contour_override(state)` for exactly this case and
never calls it anywhere. Setting it while a target is highlighted is therefore
zero-conflict; clearing it and calling `set_contour("standard_color")` on release
puts the unit back precisely as vanilla would have left it. The previous value is
remembered, so a third party that had already set it keeps its setting.

Because vanilla can no longer flash a held target white, the mod reproduces that
itself from the `selected` / `unselect` hooks, using the base game's own white.

### Three exact resolution paths, no proximity guessing

`ElementInteraction` only constructs its dummy `if Network:is_server()`, and only
the host gets `interaction():set_mission_element(...)` — that call appears nowhere
else in the game. So:

1. **Host, mission dummy** — the element is on the interaction extension.
2. **Client, mission dummy** — the same network-synced unit with no link at all,
   matched by its **exact spawn position**, because the host spawned it at
   `_values.position`. Two elements at one point resolve to nothing rather than to
   a guess.
3. **World-placed prop** — a safe, fuse box, valve or door carrying its own
   interaction extension has neither of the above. It is resolved through
   `ElementUnitSequenceTrigger`, which registers on the unit's editor id plus a
   sequence name (`coreelementunitsequencetrigger.lua:26-28`) and is looked up by
   `MissionManager:runned_unit_sequence` through `unit_data().unit_id`. This is the
   only generic link the engine offers between such a prop and the script, and
   without it that entire class of objective object is unclassifiable.

Only sequence triggers enter the unit index. `ElementEnableUnit` and friends also
name units, but "the mission can enable this prop" says nothing about what
interacting with it achieves.

A prop can be watched by several triggers; their analyses are merged rather than
one being picked, because choosing would be a guess.

### Pickup evidence comes from four places, and all four are needed

There is no single field that says "this is a collectible". There are four, in
four different places, and a given pickup usually declares exactly one of them.
The mod reads all four and treats any one as sufficient:

1. **`carry_data():carry_id()` on the unit.** Loot bags — money, weapons, coke,
   armour, artifacts — are carryables. This is the field `CarryInteractionExt`
   itself reads to decide whether the player can take one
   (`interactionext.lua:2225`, `:2241`), set from the unit's extension
   configuration (`carrydata.lua:100-107`).
2. **`_special_equipment` on the interaction extension.** What
   `SpecialEquipmentInteractionExt:apply_item_pickup` reads to decide what to hand
   the player (`interactionext.lua:2746-2754`), populated through
   `set_give_special_equipment` — defined in Lua but never called from it.
3. **`special_equipment_block` on the interaction tweak**, which vanilla uses to
   hide the prompt once you already hold the item (67 entries).
4. **The mission chain** running `ElementEquipment` or `ElementCarry`.

Each has been, at some point, the only thing standing between a real collectible
and being invisible. Cook Off's ingredients declare only (3). Keycards declare
only (2) — a `pickup_keycard` tweak is a text id, a sound, a mask-off upgrade
requirement and a blocked hint, and nothing else. Shadow Raid's loot declares only
(1) — `money_wrap` has no equipment field, just a blocked hint.

The general lesson: when a collectible is not highlighted, the question to ask is
*which of the engine's several "what does this give you" fields does this
particular unit populate*, not whether the classifier is wrong.

### Two kinds of edge, gated differently

`on_executed` **executes** its targets, so the walk requires them to be enabled
and continues through them.

A toggle's `_values.elements` are **enabled**, not executed
(`coreelementtoggle.lua:24-32` sets `_values.enabled` and nothing else). Those
targets are normally disabled at the moment we look at them — that is the entire
point of a toggle — so gating them on their own enabled state would cut every
"interact → toggle → objective" chain one hop short. They are therefore walked
without the gate, but **terminally**: the target counts for its own significance
and the walk stops. Continuing would claim that everything downstream of a
merely-eligible element is a consequence of this interaction, which is not
something the script says. A toggle pointing `"off"` is not followed at all,
since its effect is the opposite.

### The exposure gate is where spoilers are prevented

The anti-spoiler property does not come from refusing to look at disabled
elements; it comes from the **relay's own** enabled state. A toggle the mission
has not exposed is never traversed into, so nothing behind it is reachable.
`policy/visibility` then refuses anything not exposed unless the spoiler setting
is on.

Adapters run **before** the visibility policy. That ordering is what makes "an
adapter cannot reveal an unexposed objective" a property of the pipeline rather
than a rule adapter authors have to remember.

### There is no polling

`GameSetup:update` calls `controller:update`, which does two cheap checks: drain
the event queue, and evaluate only if something set a dirty flag. Every dirty mark
originates in a vanilla call the game was going to make anyway:

- `ObjectInteractionManager:add_unit` / `remove_unit` — membership
- `BaseInteractionExt:set_active` / `set_tweak_data` — exposure and classification
- `ObjectivesManager` primitives — which objective is current
- `MissionScriptElement:set_enabled` — the gate state that drives exposure

Mission-element toggles are frequent during level load, so their effect on the
reachability cache is deferred: the hook sets a flag and the graph generation is
bumped at most once per evaluation.

### Objective state is snapshotted, not replayed

Objective hooks read `ObjectivesManager:get_active_objectives()` and
`get_completed_objectives()` after the fact rather than replaying the transition.
An objective with an `amount` completes several times before it leaves the active
set, and `complete_and_activate_objective` closes out every active objective
before opening the new one — a replay would get both wrong; a snapshot cannot.

### The mock is part of the design

`tests/support/mock_game.lua` models `ContourExt`'s **priority ordering**, not just
its call surface — it maintains a sorted list, applies only index 1, and raises on
an unregistered preset exactly as the engine does.

This is not incidental. The 1.0.0 suite passed 285 tests while the mod's outlines
silently drew nothing on any unit already carrying a vanilla preset, because the
mock stored whatever colour it was handed. A stub that encodes the author's
assumptions rather than the engine's behaviour will confirm those assumptions.
Anything added to the mock should be checked against the decompiled source first.

## Known limits

- A world-placed prop that no sequence trigger watches can only be classified from
  its tweak data. Pickups are still recognised; anything else is left alone rather
  than guessed at, and appears in the diagnostic report as unresolved.
- The significance walk is bounded at 12 hops and 400 visits. A chain longer than
  that is reported `truncated` and treated as not significant.
- `ElementCounterTrigger` registers itself on a counter rather than being
  reachable through element values, so a chain that reaches an objective only via
  a counter trigger is not followed. Such a target still shows if its interaction
  is live and something else on its chain is significant.
- Position matching quantises to a 10cm grid by rounding, which relocates the cell
  boundary rather than widening tolerance. If a client's synced dummy position
  differs from the host's spawn position by enough to cross a boundary, that dummy
  falls back to tweak-data classification. Whether that happens in practice needs a
  live two-player session to establish; it has not been measured.
- Marker text is not set: `HUDManager:add_waypoint` builds its text element from a
  local that vanilla never assigns from `data`, so markers are icon, arrow and
  distance only.
