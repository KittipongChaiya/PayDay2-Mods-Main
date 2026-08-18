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
