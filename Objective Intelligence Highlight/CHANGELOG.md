# Changelog

All notable changes to Objective Intelligence Highlight are recorded here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
the project uses [semantic versioning](https://semver.org/).

## [1.0.4] — 2026-08-09

### Added

- **Body bags and hostages are no longer highlighted** (`Highlight Body Bags`,
  default off). They are carryables like any loot bag — `tweak_data.carry.person`
  and `special_person` declare `type = "being"` (`carrytweakdata.lua:184`, `:194`)
  — so 1.0.3 lit them up alongside the money. Reading the carry *type* rather than
  the id keeps this generic: a DLC body-like carryable declares the same type.
- **Bags a player has dropped are no longer highlighted** (`Highlight Bags Players
  Dropped`, default off). A thrown bag has already been found and moved, so
  marking it says nothing new. `CarryData:latest_peer_id` is set only by
  `PlayerManager:sync_carry_data` (`playermanager.lua:5337`), which runs only on
  the drop path — so the field's presence is an exact marker, not an inference.
  Its value can legitimately be `0`, so presence is what is tested.

Both filters live in the visibility policy rather than in classification: the
engine draws no distinction between these and any other carryable, so "what is
it" is unchanged and only "may the player see it" differs. Either can be switched
back on — the dropped-bag one is useful for finding a bag left behind.

## [1.0.3] — 2026-08-09

### Fixed

- **Carryable loot was not highlighted** — money, weapons, coke, armour and
  server bags, reported from Shadow Raid. Loot bags are a third pickup mechanism
  again: their tweak (`money_wrap`) declares no equipment field at all, only a
  `blocked_hint`, and no mission element sits at a bag's position. What identifies
  them is `carry_data():carry_id()` on the unit — the field `CarryInteractionExt`
  itself reads to decide whether the player can take the bag
  (`interactionext.lua:2225`, `:2241`), set from the unit's extension
  configuration (`carrydata.lua:100-107`).

  Reading it covers every carryable, so this is not a Shadow Raid fix; it applies
  to loot in every heist.

### Changed

- `Classify.is_pickup` now takes a named evidence table rather than positional
  arguments. Four independent sources had made the call site unreadable.

## [1.0.2] — 2026-08-09

### Fixed

- **Keycards were not highlighted.** Reported from a live session, alongside the
  observation that Cook Off's collectibles worked — which turned out to be the
  clue. Cook Off's three ingredients (`muriatic_acid`, `caustic_soda`,
  `hydrogen_chloride`) all declare `special_equipment_block`, and that was one of
  only two pickup signals the mod knew about. `pickup_keycard` declares no
  equipment field at all: it is a text id, a sound, a mask-off upgrade
  requirement and a blocked hint.

  Such pickups carry the item they grant on the interaction *extension* instead,
  as `SpecialEquipmentInteractionExt._special_equipment` — the field
  `apply_item_pickup` reads to decide what to hand the player
  (`interactionext.lua:2746-2754`). It is populated by the unit's extension
  configuration through `set_give_special_equipment`, which is defined in Lua but
  never called from it, so it is set locally on host and client alike.

  Reading it is now the first pickup test, which fixes every pickup of this shape
  rather than keycards specifically. No unit names, positions or heist identifiers
  were added.

## [1.0.1] — 2026-08-09

A forensic audit against the PAYDAY 2 LuaJIT source found that the 1.0.0 test
suite passed while several features did not work, because the test mock diverged
from the engine in exactly the places the mod relied on it. The mock now models
`ContourExt`'s priority ordering, which is what made most of these visible.

### Fixed

- **World-placed objective props were never highlighted.** Element resolution had
  only two paths, and both of them only ever reach the dummy units
  `ElementInteraction` spawns — `set_mission_element` is called nowhere else, and
  only on the host. A safe, fuse box, valve or door carrying its own interaction
  extension resolved to nothing and could not be classified. Added a third exact
  path via `ElementUnitSequenceTrigger`, which binds a world unit's run sequences
  to mission logic and is the only generic link the engine offers.
- **Outlines silently drew nothing on some units.** `ContourExt` applies only the
  preset at index 1 and inserts after every entry of equal or lower priority, so
  the mod's priority of 2 tied `generic_interactable` and lost, while `add` still
  reported success. Priority is now 0, the only value guaranteed to be applied.
- **HUD markers entered savegames.** They were created without `no_sync`, so
  `HUDManager:save` captured them and `HUDManager:load` restored them as orphans
  the mod could neither recolour nor remove. This also invalidated the
  save-compatibility claim made in 1.0.0, which was only ever verified for
  contours.
- **Toggled interactables were hidden for the rest of the heist.** The
  `completed` flag was set on any deactivation and never cleared, so a mission
  phase switching a door or computer off and back on left it permanently marked
  as finished.
- **The toggle relay never fired.** The walk refused to descend into disabled
  elements, which is precisely what a toggle exists to enable — so every
  "interact → toggle → objective" chain stopped one hop short. Enabling edges are
  now walked without that gate but treated as terminal, because `ElementToggle`
  only sets `enabled`; something else still has to execute the element. A toggle
  pointing "off" is not followed at all.
- **A failed contour add disabled vanilla's outline permanently.** The ownership
  record was dropped without handing `set_contour_override` back, so
  `BaseInteractionExt:set_contour` stayed suppressed for the rest of the heist.
- **The every-frame hook was the only unguarded one.** `GameSetup:update` and the
  graph build inside it now run under the same containment as every other entry
  point.
- **Reset To Defaults did not re-apply.** `Config:reset` mutated the settings
  without notifying listeners, so live highlights kept their old colours.
- **The mission graph was a one-shot snapshot.** Elements created at runtime for
  dynamically-placed instances were invisible; an enable/disable event for an
  unknown element id now triggers a re-index.
- Marker limiting, adapter refinement and registry storage no longer edit the
  caller's tables.

### Changed

- `Idstring` construction in the renderability probe is hoisted and memoised, and
  positive results are cached per unit rather than per owned unit — the probe ran
  on every candidate on every evaluation.
- The diagnostic report now runs the real candidate pipeline instead of a second
  copy of it, which had already drifted on three separate axes.

### Removed

- The "consumer" interaction role, the required-equipment probe and
  `Category.explain`: all computed, none ever read by a decision.
- `Graph:nodes_for_unit_id`'s indiscriminate unit index, replaced by the
  purposeful sequence-trigger index it exists to serve.

## [1.0.0] — 2026-08-08

First release.

### Added

- **Objective target detection** driven by two generic mechanisms and no
  per-heist data: live interaction state (which the mission script sets, and
  which vanilla already synchronises to clients) and analysis of the heist's own
  mission-element graph.
- **Six highlight categories** — collectible, current objective, advances the
  heist, optional, escape, finished — each with its own configurable colour and
  its own on/off switch.
- **Collectible classification** from interaction tweak data
  (`special_equipment_block`) and from the mission chain granting equipment or a
  carryable, so pickups are recognised even where no mission element resolves.
- **Exposure gating.** Significance is evaluated only through mission elements
  the heist has enabled, so a step behind a gate the mission has not opened stays
  dark. A clearly labelled spoiler setting overrides this.
- **HUD marker fallback** for objective targets with no renderable geometry
  (`interaction_dummy` and similar), in the same category colour as an outline
  would have used, capped and distance-sorted.
- **Adapter API** as an extension point for heists the generic rules cannot
  place. Adapters may narrow or re-categorise; they cannot introduce a target or
  reveal one the mission has not exposed. No adapters ship in this release.
- **Options menu**, English localisation, persisted settings, and a diagnostic
  report listing unresolved live interactions.
- **Headless test suite** (285 tests across 21 files) covering classification,
  mission analysis, visibility policy, presentation selection, the hook surface,
  end-to-end lifecycle, adapters, configuration, and the agreement between the
  settings schema, the options menu and the localisation table.

### Implementation notes

- Contour presets are added to `ContourExt._types` but deliberately **not** to
  `ContourExt.indexed_types`, whose array positions are the wire format for the
  vanilla contour sync messages. All contours are added with `sync = false`.
- The presets carry no fadeout, flash, raycast, material swap, damage bonus or
  `trigger_marked_event`, which keeps the per-unit contour update disabled and
  leaves mission marked/unmarked events — and therefore achievements — untouched.
- `BaseInteractionExt:set_contour_override`, which the base game defines and
  never calls, is used to suspend the interaction's direct material writes while
  a target is highlighted, and is restored on release.
- Every engine touch point is a chained `PostHook` with feature detection; a
  method missing from a game build is skipped, not fatal.
