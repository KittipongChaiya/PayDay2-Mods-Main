# Adaptive Assault Director

Assault pacing that adapts to how the crew is actually doing.

A pure tension model reads downs, custody, crew health and kill rate on the
host and keeps the session inside a tension band: when the crew is drowning,
assaults arrive lighter, sustain shorter and the breaks stretch; when the
crew is dominating, waves come in harder, last longer and the breathers
shrink. Rubber-banding in both directions, Left 4 Dead style.

## What it changes -- and what it never touches

Four numbers, each a clamped multiplier on the value vanilla just computed:
assault force, assault force pool, sustain duration, break length.

Never touched: special spawn mix, squad tactics and movement, grenades,
health, damage, accuracy, stealth, clients. No vanilla function is replaced;
five chaining SuperBLT hooks on `GroupAIStateBesiege` do all the work. If
anything in the engine looks unexpected, the director stands down until the
next assault and vanilla values flow through untouched.

## Options

Mod Options -> Adaptive Assault Director:

- **Enabled** -- master switch; off restores pure vanilla pacing immediately.
- **Adaptation strength** -- how far from vanilla the director may push
  (0 = vanilla, 1 = full range: force x0.7-1.3, pool x0.7-1.4,
  sustain x0.6-1.5, breaks x0.6-1.6).
- **Tension band** -- how much swing in crew performance is tolerated before
  the director starts adapting.
- **Log detail** -- how much goes to the SuperBLT log. Debug records every
  adjusted number; Info (the default) writes one line per assault.
- **Write diagnostic report** -- see below.

## Working out what it is doing

The director is deliberately invisible, which makes "it doesn't seem to be
doing anything" impossible to tell apart from "it is correctly staying out of
the way". The diagnostic report is the answer: press **Write diagnostic
report** in Mod Options, at any time including mid-heist, and the SuperBLT log
gets the director's live state.

    ---- Adaptive Assault Director v0.1.0 ----
    status      : running and adapting
    tension     : score 0.85   zone low   band [0.40, 0.60]
    pressure    : downs 0.00  custody 0.00  health 0.00  dominance 1.00  -> 0.15
    multipliers : force x1.13   pool x1.17   sustain x1.22   break x0.83
    strength    : 0.70
    last tick   : 150.0   budget overruns: 0

`status` names the specific reason when nothing is happening -- switched off,
no heist, you are a client, or stood down after unexpected engine state.
`pressure` is the four signals behind the score, so a score that looks wrong
can be traced to the signal that caused it. `multipliers` are read from the
same place the hooks read them, so the report cannot disagree with what the
game was handed.

## Requirements

- SuperBLT
- Host only (clients in multiplayer are deliberately inert)

## Design notes (deviations from the original spec)

Three simplifications against the design document, made deliberately:
the "damage taken in a sliding window" signal was dropped (crew health
ratio proxies it), bot health is excluded rather than down-weighted (only
human players are read), and kill rate gates on police presence rather
than scaling relative to force size. None of these changes the tension
band's behavior class; all are revisitable in tuning.

## Compatibility

Designed to coexist with Enhanced Police AI (Loud): that mod steers
squad-level commit timing, this one steers wave-level pacing -- disjoint
fields by construction.

## Development

Headless test suite (no game needed), from this directory:

    python tests/run.py            # needs: pip install lupa
    python tests/run.py tension    # only test FILES whose name contains "tension"

`tests/test_design_laws.lua` is the net under the tuning constants. Those
constants are meant to move; the laws are the properties that must survive any
value they take -- strength 0 is exactly vanilla, the response direction never
inverts, response depth is monotone, the bounds are absolute, and the shared
`NEUTRAL` table is never written through. Each law sweeps the whole input space
rather than sampling. If a law fails after a tuning edit, the constant is
wrong, not the law.
