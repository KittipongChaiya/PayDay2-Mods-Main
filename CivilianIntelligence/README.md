# Civilian Intelligence

A SuperBLT mod for PAYDAY 2 that gives civilians a small cognitive layer —
confidence, memory, personality, and awareness of each other — and uses it to
*modulate* the decisions vanilla civilian AI already makes.

It does not replace any part of civilian AI. Vanilla still decides whether a
civilian panics, where they hide, whether they call the police and whether they
drop. This mod only changes *when*, and *by how much*.

---

## The problem it solves

Vanilla civilian AI has genuinely good machinery driven by crude inputs.

It performs real perception — field of view, range, and a visibility ray — and then
judges each alert entirely on its own. A shot heard now is identical to a shot heard
by someone who has been listening to gunfire for a minute. The delay before panic is
`lerp(1, 4, distance/2000) * random()`. The police call is a bare timer. One shout
maxes every civilian's submission meter identically.

The result is a room of people who react in unison and forget instantly.

This mod adds the part that was missing: **civilians remember what they perceived,
and differ from one another in what they make of it.**

---

## What changes

| | Vanilla | With Civilian Intelligence |
|---|---|---|
| Reacting | A distance-scaled coin flip | Belief accumulates; an unsure civilian hesitates, a certain one does not |
| Reporting | A bare timer | Someone who has clearly seen what is happening reports on vanilla's schedule; someone who heard one muffled thing takes a moment to be sure |
| Evacuating | One random distribution for everyone | Spread around vanilla's own timing, symmetrically |
| Obeying a shout | Identical and instant for everyone | Personality and fear show; a hard cap guarantees a set number of shouts always works |
| Each other | Ignored, except one crude "is someone already calling" check | Panic spreads through the distress calls the game already makes |

---

## Fairness

This is the part worth reading before installing.

**A civilian never acts sooner than vanilla would have.** Hesitation can only ever
add time. This is enforced in one function, verified against the full input matrix
by the test suite, and re-checked against your live settings by the in-game
selftest.

**A civilian never learns anything it could not perceive.** Every input comes from
vanilla's own alert delivery, a detection the engine marked *verified*, or three
global facts anyone in the building would have. There is no scanning for players, no
rays, no positions the civilian was not handed — and remembered positions are
*copied*, never held by reference, because every position the engine hands out is a
live vector it mutates in place. A remembered sighting expires after eight seconds:
past that a civilian knows somebody dangerous is around but not where, which is what
a person would actually know.

**Nothing else is touched.** No new alerts, netmessages, objectives, spawns or
mission changes. No base game file is modified. Host-authoritative; clients do no
work. `math.random` is never called, so vanilla's own random sequence is left
exactly as it was.

### The one honest caveat

Because the mod may never act *sooner* than vanilla, hesitation only ever pushes
reports later — a small drift in the player's favour during stealth. It is capped
(`report_delay_max_s`, 4 s by default), applies only to civilians who genuinely have
not seen much, and is near-zero in the `vanilla_plus` profile. It is a deliberate,
bounded, configurable deviation — not a claim of neutrality. See
[docs/FAIRNESS.md](docs/FAIRNESS.md).

---

## Installation

Requires [SuperBLT](https://superblt.znix.xyz/). Drop the `CivilianIntelligence`
folder into `PAYDAY 2/mods/`.

Only the host's settings matter. Clients may have the mod installed or not; it makes
no difference either way, and there is no version handshake to get wrong.

---

## Profiles

Set one in the options menu; every individual knob remains adjustable afterwards.

- **Vanilla+** — the variance without the balance drift. Timing stays within about a
  second of vanilla; what changes is that civilians differ and remember.
- **Realistic** *(default)* — the intended experience.
- **Cinematic** — panic spreads harder and personality shows more.

`variation` at 0 makes every civilian identical, which is as close to vanilla as the
mod gets while still running. The master switch turns it off entirely.

---

## Diagnostics

From the BLT console during a heist:

```lua
CivilianIntelligence.selftest()          -- invariants, hooks installed, live counters
CivilianIntelligence.debug_civilian()    -- keys of civilians currently tracked
CivilianIntelligence.debug_civilian(key) -- one civilian's memory, personality, appraisal
```

Both are read-only. Raise **Debug Logging** in the options menu for a running trace;
it is off by default.

---

## Development

```bash
python tests/run.py              # 318 tests, bundled LuaJIT 2.1 via lupa
python tests/run.py test_decide  # one file, for a red/green cycle
luajit tests/run_tests.lua       # or a native LuaJIT
```

`tests/test_vanilla_sequences.lua` replays call sequences taken directly from the
decompiled source, each citing the file and line it reproduces. It exists because an
earlier version of this mod passed its entire suite while four of its five levers
were broken — the stand-ins encoded the mod's assumptions rather than the engine's
behaviour. When adding a test that depends on how vanilla behaves, put it there and
cite the line.

The cognitive model (`lua/mind/`) touches no engine API at all, so the whole of the
mod's judgement is verified with no game running. A boundary test enforces that
mechanically, along with "no `math.random` anywhere", "no new alerts or
netmessages", and "no information a civilian could not perceive".

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the module layout and the exact
vanilla functions each lever adjusts, and [docs/TUNING.md](docs/TUNING.md) for what
every setting does.

---

## Compatibility

Every hook is a `PreHook` or `PostHook` — the mod never overrides a vanilla
function, so other mods hooking the same civilian logic keep working, in either
order. Every hook is feature-detected: a class or method your game build does not
have costs exactly the feature that needed it.

Mission-owned civilians (safehouse NPCs and anything carrying
`ignores_aggression`) are excluded entirely — not reasoned about, not remembered,
not adjusted.
