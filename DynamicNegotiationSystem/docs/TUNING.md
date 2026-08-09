# Tuning

Every parameter, what it does to the curve, and what happens at the extremes.
All of them live in the BLT options menu; all are validated and clamped on the way
in, so nothing here can put the mod into a state the decision core rejects.

## The formula

```
pool     = w_civilian·civilians + w_police_hostage·(police + specials·multiplier)
           + w_converted·jokers

capital  = pool / (pool + half_value_pool)            saturating, 0 ≤ capital < 1
demand   = min(1, custody / crew_size)
fatigue  = min(fatigue_max, assaults·per_assault_decay + downs·down_decay)
drama    = 1 | drama_medium_mul | drama_high_mul
diff     = lerp(difficulty_mul_low, difficulty_mul_high, difficulty)

leverage = clamp( capital · (1 + demand_bonus·demand) · diff · drama · (1-fatigue)
                  - spent, 0, 1 )
```

`assaults` is the engine's `_assault_number`, used as-is. Vanilla increments it at the
anticipation→build transition (`groupaistatebesiege.lua:489`), not in
`_begin_assault_task` — so when the anticipation lever decides, it already holds the
number of assaults that came *before* this one, and the first assault reads 0.

Then, scaled by leverage and bounded by the caps:

```
stand-off  += max_extra_anticipation_s · leverage
control    += max_extra_control_s      · leverage        both drawn from one
force      ×= 1 - max_force_soften     · leverage        per-heist budget
trade under fire  ⟺  leverage ≥ engage (or ≥ release, once engaged)
```

---

## What a hostage is worth

| Parameter | Default | Range |
|---|---|---|
| `w_civilian` | 1.0 | 0–10 |
| `w_police_hostage` | 2.0 | 0–10 |
| `w_converted` | 1.5 | 0–10 |

Only the *ratios* matter — scaling all three together is equivalent to changing
`half_value_pool`. Specials carry a further multiplier on top of the police weight
(tank ×3, spooc ×2.5, taser/medic ×2, shield/sniper ×1.5, ordinary officers ×1); an
unrecognised unit type — including one another mod introduced — is neutral. A
special is never double-counted: it is removed from the plain police count before
being re-added at its own weight.

## How the pool becomes leverage

| Parameter | Default | Range |
|---|---|---|
| `half_value_pool` | 4.0 | 0.5–50 |
| `demand_bonus` | 0.5 | 0–3 |

`half_value_pool` is **the knee of the whole system**: the weighted pool at which
capital is exactly 0.5. With the default 4.0 and default weights:

| Civilians held | Capital |
|---|---|
| 1 | 0.20 |
| 2 | 0.33 |
| 4 | 0.50 |
| 8 | 0.67 |
| 16 | 0.80 |
| 32 | 0.89 |

Lower it (2.0) to make a couple of hostages persuasive; raise it (10.0) to demand a
full room. It can never reach 1, which is the point.

`demand_bonus` adds up to +50% leverage when the entire crew is in custody.

## How leverage runs out

| Parameter | Default | Range |
|---|---|---|
| `per_assault_decay` | 0.12 | 0–1 |
| `down_decay` | 0.04 | 0–1 |
| `fatigue_max` | 0.80 | 0–1 |

This is what makes the mod fair over a long heist rather than a permanent stall. At
defaults, leverage is down ~48% by the fifth assault and hits the 80% floor at the
eighth. Raise `per_assault_decay` for a sharper "the police stop listening" arc;
lower it for prolonged sieges.

`fatigue_max` below 1 guarantees a little leverage always survives, so the mod
degrades toward vanilla instead of switching off.

## Director state and difficulty

| Parameter | Default | Range |
|---|---|---|
| `drama_medium_mul` | 0.90 | 0–1 |
| `drama_high_mul` | 0.75 | 0–1 |
| `difficulty_mul_low` | 1.0 | 0–2 |
| `difficulty_mul_high` | 0.6 | 0–2 |

Set both difficulty multipliers equal to make relief difficulty-independent. Note
that Death Sentence already cuts vanilla's hostage hesitation from 30s to 10s, so
the *proportional* effect there is larger than the multiplier alone suggests.

## Lever caps

| Parameter | Default | Range |
|---|---|---|
| `max_extra_anticipation_s` | 45 | 0–120 |
| `max_extra_control_s` | 40 | 0–120 |
| `max_force_soften` | 0.25 | 0–0.5 |
| `max_total_extra_s` | 240 | 0–900 |

At full leverage on Overkill the stand-off goes from 45s (30 anticipation + 30
hesitation, less the ramp) to roughly 90s, and the control phase from ~20s to ~60s.

`max_force_soften` 0.25 takes an Overkill assault from 16 committed attackers to 12.
There is also a hard floor of 4 attackers that no configuration can go below.

**`max_total_extra_s` is the guarantee that a heist always ends.** Both delay levers
draw from it, so they cannot conspire to exceed it by each staying inside their own
cap. Once spent, the delay levers stop entirely — force softening and trading under
fire continue, since neither adds time.

## Trading under fire

| Parameter | Default | Range |
|---|---|---|
| `trade_under_fire` | on | — |
| `trade_engage` | 0.65 | 0–1 |
| `trade_release` | 0.45 | 0–1 |

`trade_release` is kept at least 0.05 below `trade_engage` automatically — setting
one moves the other if needed. The band is what stops the trade countdown, and its
network broadcast, from flickering while leverage hovers near the line.

## The cost of trading

| Parameter | Default | Range |
|---|---|---|
| `spend_per_trade` | 0.25 | 0–1 |
| `spend_recovery_s` | 60 | 5–600 |

Each completed trade subtracts `spend_per_trade` from leverage; it recovers linearly
over `spend_recovery_s`. Set `spend_per_trade` to 0 and trades become free — the
police will keep talking as long as the hostages last, which is a legitimate
playstyle but noticeably easier.

## Game modes

| Parameter | Default | Range |
|---|---|---|
| `crime_spree_scale` | 0.5 | 0–1 |

Scales every lever during Crime Spree, which stacks its own escalation modifiers on
the assault cycle. 0 disables the mod there entirely. Skirmish is always excluded —
it drives assaults from its own wave system.

## Diagnostics

| Parameter | Default |
|---|---|
| `log_level` | 0 (off) |

0 off · 1 errors · 2 warnings · 3 info · 4 debug. Level 4 logs every lever
application and is chatty; use it with `DynamicNegotiation.selftest()` when
diagnosing behaviour.

---

## Suggested profiles

**Closer to vanilla** — `half_value_pool` 8, `max_extra_anticipation_s` 20,
`max_extra_control_s` 15, `max_force_soften` 0.1, `trade_under_fire` off.

**Hostage-taking as a strategy** — `half_value_pool` 2.5, `demand_bonus` 1.0,
`max_extra_anticipation_s` 60, `max_extra_control_s` 60, `max_total_extra_s` 400.

**Long siege** — `per_assault_decay` 0.05, `fatigue_max` 0.6,
`max_total_extra_s` 600, `spend_per_trade` 0.15.
