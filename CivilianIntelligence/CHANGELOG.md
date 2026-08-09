# Changelog

All notable changes to Civilian Intelligence are recorded here.
This project follows [Semantic Versioning](https://semver.org/).

## 1.1.0

A forensic audit against the decompiled source found that four of the five levers
rested on misreadings of vanilla. This release repairs the ones that were real and
removes the ones that were not. The architecture is unchanged: every defect was at
the engine boundary, and the pure cognitive core needed no correction.

### Removed

- **Corpse awareness, entirely.** It was fed by `CopBrain:clbk_attention_notice_corpse`,
  which despite its name is the notice callback of the `civ_enemy_cbt` attention
  setting (`attentiontweakdata.lua:292`) -- a LIVE enemy at up to 8000 range, not a
  body -- and fires repeatedly on the notice-progress ramp (`coplogicbase.lua:677`).
  A civilian glancing at a masked player was being handed the largest evidence gain
  several times a second, saturating confidence and switching *off* the hesitation
  levers exactly when they should engage. The `gain_corpse` setting and the
  `lib/units/enemies/cop/copbrain` entry point are gone with it.
- **The hiding lever.** Vanilla already sets `my_data.avoid_pos` itself
  (`civilianlogicflee.lua:453`) from the alert that caused the panic, and for a
  `bullet` alert it projects the civilian onto the shot line rather than using the
  epicentre. The mod was replacing better, fresher information with worse, and never
  clearing the field afterwards. There is no vanilla capability here to improve on.
- **The `hide_bias` setting.** It was computed on every decision, shipped as a menu
  slider and a profile key, and never read by anything.
- `vo_cbt` as a percept. `CivilianLogicIdle._upd_detection` synthesises
  `{"vo_cbt", data.m_pos}` and calls `on_alert` on the *same civilian* every
  detection pass (`civilianlogicidle.lua:397`), so it was feeding civilians
  fabricated evidence and recording their own position as the threat.

### Fixed

- **Remembered positions are now copied.** Every position the engine hands out is a
  live vector it mutates in place, so storing the reference meant a remembered
  sighting silently tracked the criminal around the map forever -- through walls.
  This was the exact omniscience the mod claims to forbid.
- **Reporting hesitation now works at all.** It wrote `data.call_police_delay_t`,
  which `_delayed_alert_clbk` has already set to `t+20..30` before the flee
  transition (`civilianlogicidle.lua:257`), so the write never happened. It now
  delays the `civ_call_police` callback that `CivilianLogicFlee.enter` registers,
  which is monotone-later by construction.
- **Reaction hesitation no longer accumulates.** `on_alert` fires many times while
  one escalation callback is pending; the delay was applied on each, compounding to
  a measured 16.7s against a 2.5s ceiling -- a civilian that never panicked at all.
  It is now charged once per callback.
- **Intimidation compliance is achievable.** The gain was measured *after* vanilla
  clipped it at `submission_max` (`civilianlogicsurrender.lua:379`), so scaling by
  1/N produced a geometric series that approached the ceiling without reaching it --
  and compliance requires a 0.95 ratio (`:622`). The intended gain is now taken from
  the shout amount and the character tweak, so N shouts reach the ceiling exactly.
- **The evacuation shift no longer compounds** across flee re-entries, which had
  broken its symmetry guarantee by bookkeeping rather than by arithmetic.
- **Personalities and generator streams are released** when a civilian is. Both
  caches leaked for the whole heist -- the exact leak the registry's amortised sweep
  exists to prevent.
- **The frame budget now bounds the expensive path.** Only observation was charged;
  the decision path was reached from hook bodies the budget never saw.
- **A refused engine call is reported as refused.** `delay_callback` returned a
  constant `true`, so a build without `EnemyManager:reschedule_delayed_clbk` was
  indistinguishable from a working one.
- **The selftest prints.** It wrote through the leveled logger at `ERROR`, which is
  below the default level, so it produced no output at all. Its hook-status report
  also misattributed missing lifecycle hooks as installed.
- `init.lua` no longer raises out of its own tail when a module fails to load, which
  had made a half-broken install re-run the whole load from the next entry point
  instead of standing down.
- `U.call` no longer allocates a closure per invocation.

### Changed

- Twelve hooks and four entry points are now eleven hooks and three.
- Lever 5 moved to `runtime/submission.lua`; `runtime/actuator.lua` now holds only
  the levers that move a scheduled callback.
- The test harness replays real vanilla call sequences
  (`tests/test_vanilla_sequences.lua`), each citing the source line it reproduces.
  The previous suite passed 308/308 while every defect above was present, because
  its stand-ins encoded the mod's assumptions rather than the engine's behaviour.

## 1.0.0

Initial release.

### Added

- **A per-civilian cognitive layer.** Confidence, memory, personality and awareness
  of nearby civilians, built from the perception vanilla already performs. Civilians
  accumulate belief that something is wrong rather than judging each alert alone.
- **Memory with decay.** What a civilian saw or heard fades by half every
  `half_life_s`, so a false alarm wears off instead of leaving them permanently
  primed. Evaluated lazily on read — the mod runs no timer and polls nothing.
- **Corpse awareness.** Recorded from vanilla's own `clbk_attention_notice_corpse`,
  a notification the game raises after applying field of view, range and a
  visibility ray, and then discards.
- **Group communication.** Civilians already hear each other's distress calls
  through vanilla's alert system; those calls now raise a neighbour's confidence.
  No new alert is ever emitted.
- **Personality.** Traits derived from the mod's own seeded generator, stable for a
  whole heist and independent per civilian. `variation` at 0 makes every civilian
  identical.
- **Five behaviour levers**, each an adjustment to a value vanilla is about to read:
  reaction hesitation, reporting hesitation, informed hiding, evacuation timing
  spread, and intimidation compliance.
- **Three behaviour profiles** — `vanilla_plus`, `realistic` (default) and
  `cinematic` — each of which sets every behavioural knob, with individual knobs
  still overridable afterwards.
- Leveled debug logging, off by default, plus a read-only in-game selftest.

### Fairness

- A civilian never acts sooner than vanilla would have. Reaction and reporting
  hesitation can only ever add time.
- A civilian never learns anything it did not perceive. Every input comes from
  vanilla's own verified detections, the alerts its listener received, or global
  facts anyone in the room would know.
- No new alerts, netmessages, objectives, spawns or mission changes.
- Host authoritative; clients do no work.
- Deterministic: `math.random` is never called, so vanilla's own random sequence is
  left exactly as it was.
