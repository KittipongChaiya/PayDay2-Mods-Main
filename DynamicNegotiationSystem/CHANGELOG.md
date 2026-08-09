# Changelog

## 1.0.1

Correctness pass against the decompiled engine source. Every defect below was an
incorrect assumption about the vanilla assault cycle that the headless fixtures
encoded identically — which is why all 230 tests passed with the bugs in place. Each
fix is now pinned by a test that fails without it.

### Fixed

- **Trading under fire could shorten negotiation instead of extending it.** The lever
  treated `assault.active` as "vanilla turned the custody countdown off", but vanilla
  keeps it on for the whole anticipation phase and off for the whole regroup. It now
  reads `TradeManager._trade_countdown` and only ever claims a countdown vanilla has
  already turned off. Releasing mid-assault restores that off state; releasing at
  `_end_regroup_task` writes nothing, because vanilla has just set the value itself.
- **A leaked hesitation override could corrupt the game's tweak data permanently.**
  `on_simulation_started` reset the session without restoring first. Because
  `GroupAIStateBesiege` uses the *shared* `tweak_data.group_ai` table, the extended
  array stayed installed, was re-read as pristine, and drifted further every assault —
  surviving the mod being disabled. Both lifecycle boundaries now release first.
- **Leverage was spent on trades that never happened.** `TradeManager:on_hostage_traded`
  early-returns while a respawn is pending, and its caller fires once per hostage. The
  hook is now a *pre* hook that repeats vanilla's own guard.
- **Fatigue was off by one assault.** `_assault_number` is incremented at the
  anticipation→build transition, not in `_begin_assault_task`, so subtracting one gave
  the first *two* assaults zero fatigue and under-fatigued every one after them.
- **An unreadable difficulty granted maximum relief.** It defaulted to 0 — the easiest
  setting — where every other optional input degrades toward less mod. It now fails
  closed to 1.
- **The per-heist time budget was charged for delay the engine never applied.** Vanilla
  reads the hesitation delay only when hostages are held, but leverage can be non-zero
  from converted cops alone. The swap is now skipped entirely in that case.
- **Setting the Trade Release slider discarded the value.** Both branches of the
  hysteresis fix-up were identical copy-paste, so it moved the value that had just been
  set. The band is also now guaranteed at the bottom of the range, and is settled once
  after a settings file is fully loaded rather than per key.
- **A raise during bootstrap escaped into game startup.** `boot.lua` and `menu.lua` now
  guard `dofile`, and the load-failure reporting path no longer assumes the engine
  logger exists — the one case where it may not.

### Changed

- The trade lever's per-frame path early-outs on non-host peers before building a
  decision it can only discard, and guarded engine reads no longer allocate a closure
  per call.
- `session.add_spend` accepts the config the caller already holds instead of building a
  second copy of every setting.

### Removed

- `util.round_to`, `util.array_equal`, `session.owned_payload` and `capabilities.any` —
  shipped in the mod but only ever called by the test suite. Array comparison moved to
  the test assertions where it belongs; `util.copy_array` is now used by the
  anticipation lever, which had hand-rolled it.

## 1.0.0

First release.

### Added

- **Negotiation leverage.** A single value, recomputed at the base game's own
  assault-cycle boundaries, from the weighted hostage pool (civilians, police
  hostages and converted cops, with per-unit-type weighting for specials), how many
  of the crew are in custody, accumulated assault pressure, mission difficulty and
  the AI director's drama state. Leverage saturates in the hostage pool, so a larger
  pool always helps but never without bound.
- **Longer stand-off before an assault** (`_begin_assault_task`). Extends the base
  game's own hostage hesitation delay, so the anticipation countdown, the radio
  chatter and the HUD are all derived from the extended value in one consistent pass.
- **Longer control window between assaults** (`_end_regroup_task`). Purely additive
  on top of whatever the base game -- or another mod -- scheduled.
- **Softer assault force.** Reduces the number of attackers committed to an assault,
  bounded by an absolute floor. Spawn tables, unit types and the total force pool are
  untouched.
- **Negotiations continue under fire.** With high leverage, hostage trades keep
  running during an assault instead of being suspended, using the base game's own
  network-synced trade countdown.
- **Leverage is spent.** Each completed trade consumes leverage, which then recovers
  over time -- so trading costs standing and a heist can never be stalled indefinitely.
- **A hard per-heist delay ceiling** shared by both delay levers.
- 24 balancing parameters in the BLT options menu, with localization.
- `DynamicNegotiation.selftest()` for an in-game invariant report.
- Headless test suite (`python tests/run.py`) covering the decision core, the engine
  adapter, every lever, the hook layer, the fallback matrix and determinism.

### Guarantees

- Host-authoritative. No custom network messages; the only client-visible change
  rides the base game's own `set_trade_countdown` broadcast.
- Deterministic. No randomness anywhere in the mod.
- No save data. Session state is rebuilt from live game state, so mid-heist saves,
  loads and uninstalling all behave.
- Exact fallback to vanilla in stealth, hunt mode, Skirmish, on clients, when a
  mission script owns the assault cycle, when the group AI state is unrecognised,
  when the per-heist budget is spent, and when the mod is switched off.
