# Changelog

## Unreleased

Observability and the design-law net -- the two things that have to exist
before the tuning constants can responsibly be moved.

### Added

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
- 70 -> 91 tests.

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
