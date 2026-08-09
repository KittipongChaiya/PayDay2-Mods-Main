# Enhanced Police AI (Loud)

A SuperBLT mod that makes PAYDAY 2's law enforcement fight as a coordinated force —
but only while an assault is actually being pressed.

> **This mod makes the game harder.** That is the point of it. It changes
> **movement, timing and coordination only** — never health, damage, armour,
> accuracy, spawn counts, the force pool or assault phase durations. Player skill
> is the counter to smarter police; a stat buff would not be.
>
> If you want the improvement without the full intensity, the `restrained` preset
> and the per-subsystem toggles are real answers, and switching the mod off
> restores exactly vanilla behaviour.

---

## What it does

Vanilla's AI director decides one squad at a time and never compares them. Squads
sit on independent 15-second timers, so an assault arrives as a trickle: one squad
walks into the crew while three others hold, then another, then another.

This mod looks at the whole force once per AI cycle and gives every squad a job.

| | |
|---|---|
| **Squad coordination** | Every squad gets one job per cycle: fix, assault, breach, hold or withdraw. Nobody is sent forward unless somebody is holding the crew in contact. |
| **Commit timing** | A squad chosen to close is released past vanilla's own push threshold, so it moves when the force is ready. Squads left fixing stay on vanilla's own timing — that difference *is* the coordination. |
| **Suppression** | The grenade window is opened to coincide with an entry instead of landing after it. |
| **Breaching** | An attack that has stalled designates a charge-capable squad to force the entry. |
| **Tactical withdrawal** | A squad shot below its strength threshold retires through the game's own retire path instead of feeding a grinder. |
| **Threat evaluation** | The force focuses on whichever crew member is isolated, exposed, contesting the objective and *not* already being engaged. |

### What it deliberately does not do

Each of these was cut after tracing it to the decompiled source. None was replaced
with an approximation — see `CHANGELOG.md` for the full reasoning.

- **It does not order flanks.** Vanilla's flank search (`groupaistatebesiege.lua:3171`)
  is gated on `not push`, so a squad that is pushing cannot flank. The mod's
  guarantee is the inverse: it never removes a flank vanilla was going to make.
- **It does not repoint the assault.** `task_data.target_areas[1]` also drives
  spawn selection (`:666`).
- **It does not adapt within an assault, or synchronise commit waves.** Neither had
  a working signal behind it.

### When it is dormant

Completely, and verifiably: **stealth, anticipation, control, regroup, fade,
negotiation, and every client.** Active only during `build` and `sustain` of an
active assault, on the host. A test drives a real AI director tick with the mod
installed and compares the whole game-state tree against the same tick without it.

---

## Requirements

- PAYDAY 2
- [SuperBLT](https://superblt.znix.xyz/)

## Installing

Copy the `EnhancedPoliceAI` folder into `PAYDAY 2/mods/`. Only the host needs it.

## Settings

**Options → Mod Options → Enhanced Police AI**

| Preset | Aggression | Withdraws below |
|---|---|---|
| `restrained` | 0.35 | 45% strength |
| **`tactical`** (default) | 0.70 | 34% strength |
| `relentless` | 1.00 | 20% strength |

Aggression sets how long a squad must have held position before the mod will
commit it — interpolated across vanilla's own 4 s–15 s range (`:3073`, `:3116`),
never outside it. Coordination, suppression, breaching, withdrawal and pacing can
each be switched off independently. With all of them off the game is byte-for-byte
vanilla, which is an invariant with a test behind it.

Set **Debug Logging** to `Debug` for one line per AI cycle:

```
[EPA] debug: cycle 42: assault=2 fix=3 hold=1 | focus area 7 | grenades
```

`EnhancedPoliceAI.selftest()` in the console reports health, the gate state and
why it is dormant.

---

## How it works

**Shape the inputs, never replace the decision.**
`GroupAIStateBesiege:_set_assault_objective_to_group` decides everything a squad
does from a handful of fields. The mod runs immediately before it and adjusts what
it will read. Vanilla then makes its own decision, by its own rules.

The complete set of levers — there are two:

| Lever | The vanilla branch it drives |
|---|---|
| Back-date `group.in_place_t` | `:3116` — a squad the coordinator chose clears vanilla's `> 15` push test now instead of on its own timer. Only ever moved backwards, so it can never shorten a dwell and cancel the charge branch at `:3073`. |
| Remove `charge` from an anchoring squad | `:3073` — keeps a shield squad on its ground instead of converting to a rush. |

Plus `task_data.use_smoke` / `use_smoke_timer` for the grenade window, and
vanilla's own `_assign_group_to_retire` for withdrawal.

**The mod only ever removes a tactic, never adds one.** Removing chooses between
options vanilla already gave that unit; adding would invent behaviour.

### Architecture

```
runtime/snapshot   the only reader of live game state -- plain values, sorted order
tactics/*          the decision core: pure, deterministic, no engine access
runtime/shaping    the only writer -- one whitelist, every value domain-checked
runtime/controller the gate, the cycle, the performance budget, the fault fuse
runtime/hooks      five chaining hooks, each independently feature-detected
```

No module captures a sibling at load time — cross-module references are resolved
on call. That rule exists because the opposite shipped once: a module captured a
sibling that `init.lua` loaded three entries later, so the reference was `nil` in
the real game and only in the real game, and every test missed it because test
files load modules in their own order.

### Safety

- Every hook body is guarded; nothing can throw into engine code.
- A subsystem that faults twice in a row is disabled for the session. Vanilla
  behaviour is always the fallback and always correct.
- Performance budget: full analysis → reduced → stand down to vanilla for a tick.
- Tactic edits are restored at the start of every cycle, so nothing accumulates.

## Compatibility

Only `PreHook`/`PostHook`; no vanilla function is replaced, so a mod hooking the
same methods still runs in either install order. Host-authoritative; clients run
nothing and need not have it. Achievements and saves untouched. Every hook is
feature-detected — a method that disappears in a game update costs one subsystem
and a log line, never a crash.

## Testing

```bash
cd EnhancedPoliceAI
python tests/run.py            # LuaJIT 2.1 via lupa:  pip install lupa
python tests/run.py test_gate  # one file
```

283 tests. The suite includes a SuperBLT `Hooks` implementation that really wraps
and chains class methods, and a reduction of vanilla's assault decision
transcribed from the source — including the `not push` gate on flanking and the
arrival stamp on `in_place_t` (`:2719`), both of which an earlier version of the
stand-in omitted. `tests/test_integration.lua` boots the mod through the real
`lua/init.lua` and drives a real director tick, which is the only shape that
catches a load-order fault.

## Licence

Do what you like with it.
