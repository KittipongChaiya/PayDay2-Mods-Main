# Changelog

## [1.0.0] -- 2026-08-18

First stable release. The settings surface and the four levers are now fixed:
`strength`, the band presets and the multiplier bounds mean what they say and
will not change meaning inside 1.x.

What 1.0.0 adds over 0.1.0 is not more adaptation -- the model is unchanged --
but everything needed to trust and maintain it: a way to see what the director
is doing from inside a heist, a test net that pins the behaviour class against
future tuning, whole-heist scenario coverage, and settled answers to the three
questions 0.1.0 left open.

### Decided

The three deviations 0.1.0 recorded as "revisitable in tuning" are now settled
decisions, with the reasoning and engine references in `docs/ARCHITECTURE.md`:

- **Bots stay excluded** rather than down-weighted. `groupaistatebase.lua:1601-1606`
  splits arriving criminals into `_ai_criminals` and `_player_criminals`, and
  `all_player_criminals()` (`:3723`) and `num_alive_players()` (`:3743`) read
  only the human roster -- so exclusion is structural, not a filter the mod
  maintains. It is also the behaviour wanted: bots do not experience difficulty.
- **Dominance stays gated on police presence, not normalised by it.** The pool
  the mod scales sets `task_spawn_allowance` (`:479-480`), which gates spawning
  (`:483`, `:527`, `:543`, `:1537`) -- so police count is downstream of the
  director's own output. Normalising by it would close a positive-feedback loop
  inside a controller whose safety argument is that it settles.
- **No damage-taken window.** The pattern it would catch that crew health
  misses -- heavy damage, then healed -- describes a crew that spent a resource
  and coped. Reading that as pressure would ease off at the moment the crew
  proved it did not need easing. If a gap shows up in play, the signal worth
  adding is resource *depletion*, not damage rate.

### Added

- `docs/ARCHITECTURE.md`: the pipeline, the four hook sites with the vanilla
  line each one scales, the module table, the decisions worth knowing and the
  known limits.
- `tests/test_scenarios.lua`: whole-heist coverage, eight to twelve assault
  cycles through the real hooks. Asserts that a recovered crew is handed
  vanilla again rather than left on easy, that a steady crew settles instead of
  oscillating between zones, that nothing compounds across a dozen cycles, that
  the shared `force_pool` tweak returns byte-identical every time, and that
  strength 0 leaves an entire heist untouched.
- **Diagnostic report** (`lua/selftest.lua`, Mod Options -> *Write diagnostic
  report*). Writes the director's live state to the SuperBLT log: which gate is
  holding it off (in a sentence, not an enum), the tension score and zone, the
  four pressure components behind that score, the live multipliers, and the
  budget overrun count. It reads `controller.diagnostics()`, which reads the
  same `CT.multipliers()` the hooks read, so the report cannot drift from what
  the game is actually being handed. Nothing runs on a normal frame.
- **Log detail setting** -- `log_level` was in the config schema but had no way
  to reach it from the game. Debug records every adjusted number; Info writes
  one line per assault.
- **One summary line per assault at info level**, so an ordinary session leaves
  a readable trail without the player turning anything on. Suppressed while
  inactive, which would otherwise repeat forever for a client.
- `log.report()`, which bypasses the level filter: a report the player asked
  for that prints nothing because the level was left at `warn` is a trap.
- The tension state now records the pressure components it used, so the report
  shows the numbers that actually drove the score rather than recomputing them.

### Tests

- `tests/test_design_laws.lua` -- five properties the director must keep
  whatever the tuning constants become, each swept across the whole input space
  (every score at 0.05 spacing x five strengths x all three band presets):
  strength 0 is *exactly* vanilla, the response direction never inverts, the
  response is monotone in depth, no multiplier ever escapes its bounds, and the
  shared `NEUTRAL` constant is never written through. Verified by mutation:
  inverting one lever fails two laws with the exact case named.
- `tests/test_selftest.lua` -- covers the report, including that the
  multipliers it hands out are a copy rather than the shared `NEUTRAL` table.
- 70 -> 97 tests.

### Fixed

- The 0.1.0 entry below claimed 68 tests; that release shipped 70.

## 0.1.0 -- 2026-08-13

Initial release: the full adaptive loop.

- Pure tension model: downs (decayed), custody proxy, crew health, kill-rate
  dominance -> EMA-smoothed score with dead zone, hysteresis and asymmetric
  response (eases fast, ramps slow).
- Four pacing levers committed at vanilla's own phase moments: assault force,
  force pool (clone-on-write on tweak data, always restored), sustain
  duration, break length. All bounded, all scaled by the strength dial.
- Host-only; dormancy on any unexpected engine state; disable restores
  vanilla immediately.
- Mod Options page: enable, adaptation strength, tension band presets.
- 70 headless tests including full-pipeline assault-cycle scenarios.
