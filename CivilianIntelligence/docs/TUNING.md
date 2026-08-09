# Tuning

Every setting, what it actually does, and which direction to move it.

Settings live in `<PAYDAY 2 save folder>/civilian_intelligence.json`. An out-of-range
or corrupt value is clamped or discarded on load — the mod cannot be put into a state
its arithmetic rejects, so editing by hand is safe.

---

## Profiles

Choosing a profile writes a coherent set of values to every option below. Individual
knobs stay adjustable afterwards; the profile is a starting point, not a lock.

| Profile | For |
|---|---|
| **Vanilla+** (0) | The variance without the balance drift. Timing stays within about a second of vanilla; what changes is that civilians differ from one another and remember what they saw. |
| **Realistic** (1) | The intended experience. This is the shipped default — the profile values *are* the defaults, derived from them rather than restated. |
| **Cinematic** (2) | Panic spreads harder and personality shows most. Larger deviation from vanilla timing in both directions the mod is allowed to move. |

---

## How confidence works

A civilian accumulates weighted belief in three channels. Those are combined and run
through a saturating curve into a **confidence** in `[0, 1)`.

The curve is exactly half at `KNEE = 1.0` for a civilian of average nerve. Every gain
below is calibrated against that: one clear sighting is worth `1.2`, so seeing a
masked, armed person once puts a civilian just past halfway.

| Setting | Default | What it is |
|---|---|---|
| `gain_sight` | 1.20 | One verified sighting of something frightening |
| `gain_gunfire` | 0.90 | One shot, blast or fire heard |
| `gain_distress` | 0.35 | One neighbour heard panicking. Lowest by design: second-hand |

`half_life_s` (25) is how long belief lasts — seconds for it to fade by half. Lower
means civilians calm down quickly after a false alarm; higher leaves them primed.
Raising it costs nothing: memory is only ever evaluated when something happens.

`report_threshold` (0.62) is the confidence at which a civilian stops hesitating
entirely. **Lowering it makes the mod affect fewer civilians** — more of them reach
certainty and act on vanilla's schedule.

---

## Hesitation — the two levers that only add time

| Setting | Default | Max |
|---|---|---|
| `react_delay_max_s` | 2.5 | 10 |
| `report_delay_max_s` | 4.0 | 15 |

The longest an *unsure* civilian pauses before panicking, and before calling the
police. Applied only below `report_threshold`, and only ever added.

`report_delay_max_s` is the one setting that measurably favours the player in stealth.
See [FAIRNESS.md](FAIRNESS.md#the-balance-drift-stated-plainly). Set either to **0**
to disable that lever completely.

**If stealth feels too forgiving:** lower `report_delay_max_s` first, then
`report_threshold`.
**If civilians feel twitchy:** raise `report_threshold`, or lower `gain_distress`.

---

## The social channel

| Setting | Default | What it does |
|---|---|---|
| `social_weight` | 0.55 | How strongly a panicking neighbour raises confidence. **0 makes civilians ignore each other entirely.** |
| `social_cap` | 3.0 | How many panicking neighbours count as half the maximum effect |

`social_cap` is a saturation knee, and it is what stops a crowd talking itself into a
certainty no individual earned — the tenth panicking neighbour is worth very little
more than the third. Lower values make a crowd convincing sooner.

**If panic cascades feel like a chain reaction:** raise `social_cap` or lower
`social_weight`.

No new alerts are created. This rides the distress calls vanilla already propagates.

---

## Evacuation

| Setting | Default | What it does |
|---|---|---|
| `evac_delay_spread_s` | 4.0 | How much earlier or later than vanilla an individual leaves |

`evac_delay_spread_s` is **symmetric**: the average civilian leaves at exactly the
vanilla time, so the number available as hostages is unchanged. Set to 0 for vanilla
timing.

---

## Intimidation

| Setting | Default | What it does |
|---|---|---|
| `compliance_spread` | 0.45 | How much personality and fear change how readily a shout lands. **0 makes every civilian comply exactly as vanilla does.** |
| `max_shouts_to_comply` | 2 | A hard ceiling — this many shouts *always* works |

`max_shouts_to_comply` is a guarantee, not a tendency: no combination of personality
or settings can exceed it. At 1 the lever can only ever make civilians comply *harder*
than vanilla, never slower.

**If intimidation feels unreliable:** set `max_shouts_to_comply` to 1, or lower
`compliance_spread`.

---

## Personality

`variation` (0.70) scales every trait. At **0** every civilian is identical and
behaves like the average — as close to vanilla as the mod gets while still running.

Traits are drawn per heist from the mod's own generator, so the same heist always
produces the same people. They are unbiased: every trait averages to zero across a
crowd, so the mod widens the spread of behaviour without moving its centre.

The five traits, all in `[-1, 1]`:

| Trait | Effect |
|---|---|
| `nerve` | How much evidence is needed before believing it, and how easily frightened |
| `compliance` | How readily a shout is obeyed |
| `initiative` | How quickly they act on what they concluded |
| `sociability` | How much a neighbour's fear moves them |
| `resolve` | Whether they stay hidden or run for an exit |

---

## Performance

`max_events_per_frame` (32) is how many civilians the mod will think about in one
frame. Above it, the layer falls back to vanilla for the rest of that frame — which
bounds the worst case when an explosion alerts a whole room at once.

Per-event cost is a lazy decay, an appraisal and a decision: plain arithmetic on a
fixed-size record, no allocation in the common path.

`CivilianIntelligence.selftest()` reports the overrun count. A number that climbs
steadily means the budget is too low for that heist. **Lower it if you see stutter in
crowded heists; raise it if the selftest reports frequent overruns.**

---

## Diagnostics

`log_level` — 0 off (default), 1 errors, 2 warnings, 3 info, 4 debug. Level 4 writes
a line per civilian event; use it only when investigating something.

```lua
CivilianIntelligence.selftest()          -- invariants against your live settings
CivilianIntelligence.debug_civilian()    -- keys currently tracked
CivilianIntelligence.debug_civilian(key) -- memory, personality, appraisal
```
