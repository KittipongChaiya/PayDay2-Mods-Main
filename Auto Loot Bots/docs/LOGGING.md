# Auto Loot Bots — Diagnostics & Logging

A structured observation layer for the mod. It records what every subsystem is
doing, warns when internal state goes wrong, and lets you dump the whole picture
at runtime.

It is **observation only**. Nothing in this layer can change how the bots behave —
that is enforced structurally, not just intended (see [Safety](#safety)).

---

## Quick start

**"My bots aren't doing anything."**
Open the SuperBLT log. The mod reports the specific reason it is idle:

```
[ALB] 21:04:11.882 f1421 t0 DEBUG controller  not running: this heist has gone loud and loud support is off
```

**"Something is wrong and I want to report it."**
Options → Mod Options → Auto Loot Bots → Diagnostics → **Dump Everything**, then
attach your SuperBLT log. The flight recorder is on by default, so the dump
includes the last 512 events even though file logging is off.

**"I want to watch it work."**
Set **Log Level** to `DEBUG` (4). For per-event detail, `TRACE` (5).

---

## Log levels

| Value | Level | What you get |
|---|---|---|
| 0 | OFF | Nothing. The layer detaches completely — see [Cost](#cost). |
| 1 | ERROR | Failures only. |
| 2 | WARN | Failures plus derived warnings (stuck bots, duplicate reservations…). |
| 3 | INFO | **Default.** Assignments, deliveries, mission changes, activation. |
| 4 | DEBUG | Decisions and rejections — why a bag was skipped, why a gate closed. |
| 5 | TRACE | Every event dispatch, every task start, every manager tick. Very noisy. |

> These numbers are **frozen**. `TRACE` was added *above* `DEBUG` rather than
> renumbering, so a `log_level` saved by an earlier version still means what it
> meant then.

---

## Reading a line

```
[ALB] 21:04:12.104 f1438 t7 INFO  jobs        unit_31(dallas)/free:pickup task=12 bag=unit_88 delivering to escape_vehicle (attempt 1)  <loud/escape_open>
      │            │     │  │     │           │                        │        │                                                        │
      timestamp    frame tick level subsystem  bot / its AI state       task id  bag id                                     mission state
```

| Field | Meaning |
|---|---|
| `ts` | Wall clock, to the millisecond. |
| `frame` | Frames since the mod loaded. PAYDAY 2 exposes no frame counter, so this is the mod's own — it advances even while the mod is idle, so records stay ordered. |
| `tick` | Throttled controller scans. Several frames per tick. |
| `sub` | Subsystem — see below. |
| `lvl` | Severity. |
| `bot` | Unit key, plus the character name when identifiable. |
| `ai_state` | The bot's vanilla objective type and our phase, e.g. `free:pickup`. `idle` means no objective; `-` means it could not be read. |
| `task` | Loot job id or coordinator task instance id. Stable for the life of that work. |
| `bag` | Bag unit key. |
| `mission` | `stealth` or `loud`, plus escape state when known. |

Fields that do not apply show `-`.

Lines from the pre-4.1 logger keep their original `[Auto Loot Bots] …` format, so
nothing that parsed the old log breaks.

---

## Subsystems

Set **Subsystem Filter** to a comma-separated list to see only those, e.g.
`nav,jobs,scheduler`. Empty means everything.

`boot` · `config` · `controller` · `mission` · `loot` · `reservation` ·
`scheduler` · `jobs` · `nav` · `delivery` · `tasks` · `drills` · `ecm` ·
`behavior` · `threat` · `combat` · `priorities` · `sync` · `events` ·
`registry` · `hooks` · `perf` · `watchdog` · `cmd` · `misc`

---

## Settings

All under Options → Mod Options → Auto Loot Bots → Diagnostics.

| Setting | Default | Effect |
|---|---|---|
| `log_level` | `3` (INFO) | Severity threshold. |
| `log_subsystems` | `""` | Comma-separated allow-list; empty = all. |
| `log_ring` | **on** | Flight recorder. In-memory only, no disk access. |
| `log_ring_size` | `512` | Events retained by the recorder. |
| `log_to_file` | off | Rotating text log in your save folder. |
| `log_json` | off | JSON Lines log, for automated analysis. |
| `log_color` | off | ANSI colour. See the note under [Honest limitations](#honest-limitations). |
| `log_file_max_kb` | `512` | Rotate past this size. |
| `log_file_keep` | `3` | Rotated generations kept. |
| `log_watchdog` | **on** | Automatic warnings. |
| `log_metrics` | off | Timing percentiles, cache rates, memory snapshots. |

**A default install writes no files.** Only `log_to_file` / `log_json` open one,
and a test enforces that.

Files are written to your PAYDAY 2 save folder:
`auto_loot_bots_log.txt`, `auto_loot_bots_log.jsonl`, rotated to `.1`, `.2`, …

---

## Automatic warnings

With `log_watchdog` on, these are reported at WARN as soon as they appear —
**once per occurrence**, not once per second:

| Warning | Means |
|---|---|
| `duplicate reservation` | Two bots hold the same bag. |
| `duplicate job` | Two jobs target one bag. |
| `invalid state` | A job is in a phase the state machine never produces. |
| `claim leak` | A drill/ECM resource nobody can claim again. |
| `deadlock` | A job stuck in one phase for over 45s. |
| `excessive retries` | A bag re-delivered far past the retry cap. |
| `unknown setting present` | A stale save file, or another mod writing into ours. |
| `performance spike` | A scan phase took 8× its running mean (needs `log_metrics`). |

The invariants behind these are shared with the in-game self-test
(`AutoLootBots:self_test()`), so the two can never disagree.

---

## Debug commands

In the SuperBLT console (launch with `-console`), or the matching menu buttons:

| Command | Shows |
|---|---|
| `AutoLootBots.dbg:jobs()` | Live loot jobs and coordinator task instances. |
| `AutoLootBots.dbg:reservations()` | Bag↔bot table, blackboard claims, inconsistencies. |
| `AutoLootBots.dbg:scheduler()` | Assignment mode, scoring weights, recent timings. |
| `AutoLootBots.dbg:bots()` | Every AI teammate: state, job, carry status. |
| `AutoLootBots.dbg:mission()` | Mode, escape state, drop-offs, why bags were skipped. |
| `AutoLootBots.dbg:nav()` | Cache hit rates, stuck recoveries. |
| `AutoLootBots.dbg:perf()` | Percentiles, counters, memory. |
| `AutoLootBots.dbg:watchdog()` | Outstanding warnings. |
| `AutoLootBots.dbg:settings()` | How diagnostics are currently configured. |
| `AutoLootBots.dbg:tail(n)` | Replay the last *n* recorded events. |
| `AutoLootBots.dbg:all()` | Everything, in diagnosis order. |
| `AutoLootBots.dbg:help()` | This list. |

Dumps work **even at `log_level` OFF** — someone reporting a bug is on defaults,
and a dump that went silent in production would be useless exactly when needed.

---

## Cost

At `log_level` OFF the layer detaches entirely: the taps unwrap the event bus and
the task registry back to the untouched originals, the watchdog switches itself
off so the manager registry skips it, and every sink but the console is removed.

Below its threshold, a log call costs one field read, one table index and a
boolean test. The message is formatted **after** the gate, which is why call sites
pass `fmt, ...` rather than a built string:

```lua
-- correct: nothing is built unless the line is actually wanted
L:debug(L.SUB.nav, ctx, "recovered after %ds", n)

-- wrong: the concatenation happens whether or not the line is kept
L:debug(L.SUB.nav, ctx, "recovered after " .. n .. "s")
```

`tests/test_log_overhead.lua` measures this against a no-op baseline and asserts
no heap growth over 20,000 suppressed calls — it is a regression guard, not a
marketing number.

For a hot loop that would have to build arguments regardless, gate first:

```lua
if L:on(L.SUB.loot, L.TRACE) then
    L:trace(L.SUB.loot, nil, "%s", expensive_summary())
end
```

---

## Safety

The layer cannot change how the bots behave, and that is enforced rather than
promised:

- **Log calls are statements.** They return nothing a caller reads.
  `tests/test_log_overhead.lua` reads the source of every gameplay module and
  fails if a log call appears in an assignment, a `return`, or a condition.
- **The pre-existing test suite is the gate.** All 184 tests that existed before
  this layer still pass, unmodified.
- **Sinks are isolated.** A sink that throws is caught; one that throws three
  times is detached for the session with a single ERROR line.
- **Every game-facing read is guarded.** A dead unit or a missing manager yields
  a placeholder, never an error inside a log call.

---

## Honest limitations

**"Thread safety" does not apply here.** PAYDAY 2 runs a single Lua state; there
are no OS threads to race. The real hazard is *re-entrancy* — our hooks fire
inside engine code. What ships instead: pcall-guarded sink writes, auto-detach on
repeated failure, and no logging call that can propagate an error into the engine.
Calling this "thread-safe" would be inaccurate.

**Colour is opt-in, not detected.** SuperBLT's `log()` writes to a *file*, not a
terminal, and there is no TTY to probe from inside the game. Enable `log_color`
only if you are reading the log through something that interprets ANSI codes; in a
plain text file the escapes appear as noise.

**`frame` counts frames since the mod loaded**, not since the game started —
PAYDAY 2 exposes no frame number of its own.

**Percentiles are over a recent window** (the last 256 observations per series),
not the whole session. That is deliberate: a p95 diluted by twenty minutes of
history hides the spike that started a minute ago.

---

## For developers

```
lua/logging/core.lua        levels, subsystems, the gate, record dispatch
lua/logging/format.lua      text and JSON Lines formatters, ANSI colour
lua/logging/sinks.lua       console, flight recorder, rotating file, JSON
lua/logging/context.lua     ambient context: frame, tick, mission, bot identity
lua/logging/tap.lua         automatic instrumentation of the shared chokepoints
lua/logging/metrics.lua     counters, timing series, cache ratios
lua/logging/invariants.lua  shared state invariants (self-test + watchdog)
lua/logging/watchdog.lua    derived warnings; a registered manager
lua/logging/commands.lua    the ALB.dbg.* dumps
lua/log.lua                 compatibility facade for the pre-4.1 API
```

Emitting from a new subsystem:

```lua
local L = ALB.logger
local C = ALB.log_context

L:info(L.SUB.jobs, C.for_bot(bot, { task = job.id, bag = job.bag_key }),
    "delivering to %s (attempt %d)", dest.kind, job.deliver_attempts)
```

Add a new subsystem id to `SUB_LIST` in `logging/core.lua` — that is what makes it
selectable in the filter.

Run the suite:

```bash
cd "Auto Loot Bots"
python tests/run.py       # needs `pip install lupa`
# or, with a native LuaJIT 2.1:
luajit tests/run_tests.lua
```
