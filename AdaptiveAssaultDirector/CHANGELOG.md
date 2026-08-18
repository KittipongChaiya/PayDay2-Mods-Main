# Changelog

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
- 68 headless tests including full-pipeline assault-cycle scenarios.
