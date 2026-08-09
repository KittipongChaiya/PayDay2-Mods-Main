# Architecture

## The shape of it

```
vanilla alert / detection / corpse notice
        │  (PreHook — observe only, never block)
        ▼
runtime/percept ──── the only module that interprets live civilian state
        ▼
mind/memory ········ decaying belief, evaluated lazily (no timer, no polling)
        ▼
mind/appraisal ····· memory + personality → confidence, fear
        ▼
mind/decide ········ → intent { react_delay_s, report_delay_s, evac_shift_s,
                               compliance_mul, hide_bias }
        ▼
runtime/actuator ─── the only module that writes. Five bounded adjustments.
```

`mind/` is pure arithmetic — no engine, no globals, no I/O, no randomness beyond the
mod's own seeded generator. That boundary is why the entire cognitive model can be
verified with no game running, and `tests/test_boundary.lua` enforces it against the
source rather than trusting review.

## Modules

| Module | Responsibility |
|---|---|
| `log` | Leveled logger. Cannot throw (formatting is guarded); costs one integer compare when off. |
| `core/util` | The three engine guards (`try`/`get`/`call`) and the numeric guard (`num`). Every engine read and every raw number goes through one of them. |
| `core/rng` | Lehmer/MINSTD with Schrage's trick, per-civilian substreams. Exists so `math.random` is never called. |
| `core/capabilities` | `{class, method}` requirement matrix per feature. A missing method costs that feature, never the mod. |
| `core/budget` | Per-frame event ceiling. Above it the layer degrades to pass-through. |
| `config` + `config/profiles` | `SPEC` is the single source of truth for defaults, menu, validation and persistence. Profiles write through `config.set`, so they cannot install an out-of-range value. |
| `mind/memory` | Fixed-shape, bounded, lazily-decaying belief per civilian. |
| `mind/persona` | Unbiased traits from a per-civilian substream, scaled by one dial that reaches zero. |
| `mind/appraisal` | Combines memory, personality and global facts into `confidence` and `fear`. |
| `mind/decide` | Turns that into an intent. **Where the fairness invariants are enforced.** |
| `runtime/percept` | The engine boundary. **Where the fairness claim is true or false.** |
| `runtime/registry` | One record per civilian, disposed of amortised. |
| `runtime/actuator` | The timing levers — everything done by moving a callback vanilla scheduled. |
| `runtime/submission` | Lever 5: the pre/post bracket around the submission meter. |
| `runtime/controller` | Orchestration and the stand-down gate. |
| `runtime/hooks` | Wiring. One line per hook. |
| `selftest` | Re-checks the invariants against *live* settings. |

## Entry points

Four, because the classes appear at different times:

| `mod.txt` hook | Script | Installs |
|---|---|---|
| `lib/setups/gamesetup` | `boot.lua` | Heist lifecycle |
| `lib/units/civilians/civilianbrain` | `attach_civilian.lua` | Civilian logic hooks |
| `lib/managers/menumanager` | `menu.lua` | Options page and localization |

`civilianbrain` requires every `CivilianLogic*` class at the top of its own file, so
it is the first moment those class tables are guaranteed to exist. Hooking them from
`gamesetup` would silently install nothing.

`init.lua` is idempotent and every entry point calls it, so whichever runs first
initialises the mod.

## Every vanilla function touched

| Hook | Vanilla function | What it does |
|---|---|---|
| `CI_SimStarted` / `CI_SimEnded` | `GroupAIStateBase:on_simulation_started` / `_ended` | Seed the generator; release everything |
| `CI_IdleAlertPre` | `CivilianLogicIdle.on_alert` | Observe the alert |
| `CI_IdleAlertPost` | `CivilianLogicIdle.on_alert` | **Lever 1** — delay `my_data.delayed_alert_id` |
| `CI_DetectionPost` | `CivilianLogicIdle._upd_detection` | Observe a verified sighting |
| `CI_FleeAlertPre` | `CivilianLogicFlee.on_alert` | Observe |
| `CI_FleeEnterPre` | `CivilianLogicFlee.enter` | **Lever 4** — shift `data.run_away_next_chk_t`, before `enter` calls `schedule_run_away_clbk` |
| `CI_FleeEnterPost` | `CivilianLogicFlee.enter` | **Lever 2** — delay the `civ_call_police` callback `enter` just registered |
| `CI_SurrenderAlertPre` | `CivilianLogicSurrender.on_alert` | Observe |
| `CI_IntimidatePre` / `Post` | `CivilianLogicSurrender._delayed_intimidate_clbk` | **Lever 5** — scale the submission that shout conferred |

All eleven are `PreHook`/`PostHook`. The mod never overrides a vanilla function, and
every hook body is wrapped so nothing escapes into engine code — these run inside a
civilian's detection pass, where a raised error is a crash, not a bug.

## Why the levers work the way they do

**Levers 1, 2 and 4 all move a scheduled callback**, through one guarded function.
Vanilla exposes no getter for a pending callback's time, so the actuator reads
`EnemyManager._delayed_clbks` directly, bounded to 512 entries, and confirms the
result by reading the schedule back rather than trusting the call. An engine build
that stores it differently costs the lever, and losing a lever always means that
civilian behaves as vanilla — a safe answer.

**Lever 2 originally wrote `data.call_police_delay_t` and was completely inert.**
`CivilianLogicFlee.enter` reads that field as
`math.max(data.call_police_delay_t or 0, t + lerp(1, 10, random))`, which looks
structurally safe — but `CivilianLogicIdle._delayed_alert_clbk` sets the same field
to `t + 20 + 10*random()` *before* the flee transition
(`civilianlogicidle.lua:257`), and `CopLogicBase._exit` is a synchronous `set_logic`
(`coplogicbase.lua:177`), so by the time `enter` runs it already holds `t+20..30` —
always beyond the lever's 15s ceiling. Writing the field *earlier* would be worse:
vanilla's `or` would keep the smaller value and call the police **sooner**, which is
invariant I1 inverted. Hence the relocation to the callback.

**Levers 1, 2 and 4 are each charged once per callback.** `on_alert` fires many times
while one escalation callback is pending, and `flee.enter` runs again on every
flee → surrender → flee cycle. Applying a delay per call compounded without bound.

`EnemyManager:reschedule_delayed_clbk` raises a `debug_pause` for an id it does not
hold, so every reschedule first checks the logic's own `delayed_clbks` bookkeeping.

**Lever 5 uses a pre/post bracket**, but scales the *intended* gain rather than the
observed delta. Vanilla clips: `submission_meter = math.min(submission_max, meter +
adj)` (`civilianlogicsurrender.lua:379`), and `submission_intimidate` is 120 against
a max of 60..120, so one shout always saturates and the observed delta is
`(max - before)`. Scaling that by `1/N` produces a geometric series — 0.5, 0.75,
0.875 … — that approaches the ceiling without reaching it, while compliance requires
a 0.95 ratio (`:622`). The intended gain is `amount * submission_intimidate`, and the
hook has both (`params` is `{data, amount, aggressor_unit}`), so N shouts now reach
the ceiling exactly.

**Lever 4 is the only one allowed to move earlier**, because its shift is symmetric
by construction: `resolve` is drawn symmetrically about zero, so the spread of
departure times widens without the mean moving. The number of civilians available as
hostages at any moment is unchanged on average.

**Lever 3 was removed rather than repaired.** It set `my_data.avoid_pos` before
`_find_hide_cover` ran. Vanilla already does that itself
(`civilianlogicflee.lua:453`) from the alert that caused the panic — more current
than anything remembered — and for a `bullet` alert it projects the civilian onto the
shot line rather than using the epicentre, so the civilian moves out of the line of
fire rather than merely away from a point. There was no vanilla capability here to
improve on.

## No polling

The mod owns no `update` hook, no queued task and no timer.

Memory decays lazily — a value is stored with the time it was last touched, and every
read computes `stored * 0.5 ^ (elapsed / half_life)` on the spot. Registry cleanup is
amortised: each event advances a cursor by one and inspects exactly that entry. A
civilian who perceives nothing costs nothing; a quiet heist costs nothing at all.

## Group communication without scanning

Civilians already hear each other. `CivilianBrain:on_cool_state_changed` registers a
calm civilian to receive `vo_distress`, and a panicking one propagates exactly that
alert. So "communication between nearby civilians" is implemented by *recording the
distress alerts a civilian actually received* — vanilla has already applied radius,
access filter and obstruction. Perception-legal by construction, zero extra cost, and
no new alert is ever emitted.
