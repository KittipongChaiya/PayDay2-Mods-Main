# Architecture

## The one idea

**The engine wrappers never think.**

`TeamAILogicIdle._get_priority_attention` runs several times a second for every
bot, from four different logic states. If it did any reasoning, this mod would be
a frame-time problem no matter how good the reasoning was.

So the reasoning happens once per tick, in one place, and is written to a
blackboard as *advice*. The wrappers do one table lookup and one expiry
comparison. That single decision is why ~70% of the code is pure Lua with no
engine references at all — and therefore why it can be unit tested exhaustively
with no game running.

## The layers

```
patch  ──▶ tactics ──▶ command ──▶ analysis ──▶ world ──▶ core
                                                  gate ──▶
controller ──▶ everything
```

Arrows point one way and `tests/test_boundaries.lua` fails the build if any file
reaches upward.

| Layer | Files | Touches the engine? |
|---|---|---|
| `core/` | util, log, events, config, profiles, budget, rng, blackboard | no (except `SavePath` for settings) |
| `world/` | geometry, roster, threats | reads it, once per tick, into plain records |
| `analysis/` | threat_score, target_matrix | **no** — pure |
| `command/` | focus_fire, roles, commander | **no** — pure |
| `gate.lua` | the loud gate | reads group AI state |
| `patch/` | apply, interop | the **only** writer of engine tables |
| `tactics/` | priority, cadence, cover, rescue | the wrappers themselves |
| `controller.lua` | the tick | orchestrates |

`world/geometry.lua`, `analysis/*` and `command/*` are forbidden from naming
`managers`, `World`, `TimerManager`, `Network`, `mvector3` or `Vector3` — a test
enforces it. Positions are converted out of `Vector3` exactly once per tick, in
`world/`, and everything downstream is plain `{x, y, z}` tables.

## A tick

```
gate → roster → threats → rank → matrix → focus + roles → advice → rescue → prune
```

Four times a second, during loud, on the host. Nothing reads back up the chain,
so the pipeline can be truncated from the bottom when the budget says so.

| Stage | Dropped at shed level | Call site |
|---|---|---|
| perception (`threats.snapshot`) | 1 | `controller.lua` |
| the commander | 2 | `controller.lua` |
| everything (detached) | 3 | the gate |

Both named stages have a real call site. A rung nobody asks about would be a
documented ladder step that sheds nothing, which is worse than having two rungs.

When the commander is skipped the previous plan stays on the blackboard until it
expires, and then bots simply behave like vanilla. Every failure path in this mod
ends at "behave like vanilla".

## Install timing

Seams are **registered** at load and **installed** on the first `loud_opened`
event. Two consequences, both deliberate:

1. A stealth-only heist never writes to the engine at all.
2. Installing last makes this mod the outermost wrapper, so a mod that patched
   at load time keeps working underneath.

`patch/apply.lua` captures whatever function is in the slot at install time and
calls it. It never assumes that function is vanilla's.

`Ctl:reset()`, on a new heist, calls `patch:restore()` — which puts each original
back only where this mod is still the outermost wrapper, and leaves the seam
alone where another mod has layered on top since. Without that, the wrappers
would survive into the main menu and through the next heist's stealth phase, and
the "nothing is installed before the alarm" guarantee would hold only for the
first heist of a session.

## Containment

Every installed wrapper is wrapped again by `patch/apply.lua`'s `contain()`,
which runs the replacement inside `pcall` and, on any error, returns the
**original's** result instead. It takes fixed arguments and returns fixed values
so that it allocates nothing per call: it sits on functions that run several
times a second per bot, and a varargs table there is GC churn on the game's
hottest AI path. A call wider than four arguments falls back to a
correct-but-allocating path rather than silently dropping one. A bug in this mod degrades a bot to vanilla
behaviour; it cannot propagate into an engine callback and take the heist down.

Errors are counted per context and logged once through `U.report`. A repeating
error must never become per-frame console spam.

**The mod never raises.** Not in a guarded block, not to signal a state, not to
route a message into the logger — a test reads the source and fails the build on
any `error(` or `assert(`. This is not a style preference: SuperBLT intercepts
`error()` at the C++ layer during its hook-file load phase, so a raise there is
fatal even when a `pcall` is already wrapped around it. Every failure path in
this mod returns a value and reports through `U.report`.

## Determinism

Two hazards, both handled:

- **Hash order.** LuaJIT does not guarantee `pairs()` order, and the engine keys
  everything by unit key. Every iteration that feeds a decision goes through
  `util.sorted_keys()`, which sorts a `tostring()` projection and returns the raw
  keys.
- **`unit:key()` is userdata.** It has no `<`, so sorting raw keys raises. The
  test harness's opaque-key stand-in reproduces that faithfully, so a module that
  tried would fail the suite rather than the player's heist.

The same principle governs the whole harness: `tests/support/mock_game.lua`
derives `is_very_dangerous`, `is_shield` and `char_tweak` from a character name
using the real `charactertweakdata.lua` values, and refuses a `record.status` the
engine never writes. A stand-in that lets a test hand itself a flag the engine
would not have set does not validate the mod — it validates it against a game
that does not exist.

Ties everywhere break on the key, never on traversal order.
`tests/test_determinism.lua` shuffles the input forty ways and asserts an
identical plan.

## Networking

There is none. No custom message, no sync, no versioning. Decisions are made on
the host, and what clients see is the ordinary replication of bot movement and
fire that the game already does. That is what makes the mod safe for
host/client sync, saves and achievements — there is simply nothing to break.
