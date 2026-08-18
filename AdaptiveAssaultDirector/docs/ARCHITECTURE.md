# Architecture

Line references are to `Payday-2-LuaJIT-Complete-master/` in this repository.

## The problem

PAYDAY 2's assault pacing is fixed per difficulty. The same wave arrives with
the same force, sustains for the same span and is followed by the same break
whether the crew is cruising or has been down three times in the last minute.
Vanilla does measure how the crew is doing -- `_downs_during_assault` at
`groupaistatebesiege.lua:768` -- but only to decide which of Bain's three
end-of-assault voice lines to play. Nothing feeds it back into the pacing.

This mod closes that loop, and does so without becoming a difficulty mod: it
must be able to make a heist *easier*, must never touch what the police are
capable of, and must be invisible when the crew is doing fine.

## Pipeline

Once per tick, budgeted, host only:

    snapshot  ->  tension  ->  levers  ->  cache
    (engine)     (pure)       (pure)       (read by hooks at phase moments)

The hooks never compute. They read `controller.multipliers()` at the exact
moment vanilla commits a number, and scale it. Every value the mod writes is
`vanilla_value * clamped_multiplier`, so vanilla's own difficulty scaling,
balancing multipliers and mission-script overrides all still apply first.

The four moments, and what vanilla computed there:

| Hook site | Vanilla line | What is scaled |
|---|---|---|
| `_begin_assault_task` | `:424` | `assault_task.force` |
| `_upd_assault_task` (sustain entry) | `:531` | `task_data.phase_end_t` |
| `_upd_assault_task` (pool read) | `:479` | `_tweak_data.assault.force_pool` |
| `_end_regroup_task` | `:781` | `task_data.next_dispatch_t` |

## Modules

| Module | Responsibility |
|---|---|
| `core/util` | Clamp, lerp, count. No engine access. |
| `core/log` | Levelled logging; `report()` bypasses the level filter. |
| `core/budget` | Per-tick CPU guard. An overrun costs the next tick. |
| `core/session` | Per-heist lifecycle flags. |
| `config` | Every tuning constant, named, in one table. |
| `director/snapshot` | The **only** module that reads the engine. Every read guarded; any missing object returns nil. |
| `director/tension` | The tension model. Pure. Returns a new state table. |
| `director/levers` | Tension -> four multipliers. Pure. |
| `runtime/controller` | Orchestration, gating, the multiplier cache, `diagnostics()`. |
| `runtime/hooks` | The engine boundary. Five chaining hooks; writes four fields. |
| `selftest` | The on-demand diagnostic report. |
| `menu` | Mod Options page and settings persistence. |

## Decisions worth knowing

### Everything is a multiplier, and neutral is exactly 1

The hooks compare the multiplier against `1` to decide whether to write **at
all** (`hooks.lua`). A neutral multiplier therefore means vanilla's value is
never touched, not that it is multiplied by one and written back. This is why
`test_design_laws` asserts exact equality rather than approximate: a multiplier
of 0.9999 at strength 0 would start writing values vanilla never asked for, and
would defeat the "off means off" promise.

### `force_pool` is clone-on-write because there is no field to scale

Vanilla recomputes the pool as a *local* on every `_upd_assault_task`
(`:479`), so there is no stored value to adjust. The only lever is the shared
tweak table it reads from. The mod copies the original values, scales the table
in place, and restores it at assault end, on disable, and on uninstall. This is
shared state that other mods and vanilla both read, so restore is mandatory,
not best-effort -- `test_scenarios` drives twelve scale/restore cycles and
asserts the table comes back byte-identical.

### The break is scaled only when vanilla actually scheduled it

`:779` guards the assignment with `if not self._task_data.assault.next_dispatch_t`.
A pre-hook records whether the field was nil so the post-hook can tell "vanilla
just set this" from "something else set it earlier". Scaling unconditionally
would compound a delay a mission script owns.

### Bots are excluded because the engine already separates them

`groupaistatebase.lua:1601-1606` splits arriving criminals: `is_AI` goes to
`_ai_criminals`, everyone else to `_player_criminals`. `all_player_criminals()`
(`:3723`) and `num_alive_players()` (`:3743`) both read only the human roster.

So this is not a filter the mod maintains -- it is structural. It is also the
behaviour we want: bots do not experience difficulty. They have their own
health rules, they are replaced for free, and a solo player with three bots is
having a solo experience. Reading them would make that session look like a
four-person crew that never quite struggles.

> Recorded as a deviation from the design document, which called for
> down-weighting bots rather than excluding them. Ratified: down-weighting
> would need a weight that only live data could justify, and the engine's own
> roster split makes exclusion the simpler and more honest reading.

### The dominance signal is gated on police presence, not normalised by it

`dominance` asks "is the crew killing fast?", gated on there being police to
kill. The obvious refinement -- normalise the kill rate by how many police are
actually present -- is deliberately **not** done, because police count is
downstream of the director's own output.

`force_pool` (which the mod scales) sets `task_spawn_allowance` at `:479-480`,
which gates spawning at `:483`, `:527` and `:543`, incrementing `force_spawned`
per spawn at `:1537`. Normalising by police count would therefore feed the
director's output back into its input: raise the force, more police exist, the
same kill rate now reads as *less* dominant, so raise the force again. That is
a closed positive-feedback loop inside a controller whose entire safety
argument is that it is bounded and settles.

> Recorded as a deviation from the design document, which called for scaling
> the kill rate relative to force size. Ratified on stability grounds. If a
> future version wants force-relative dominance, it must normalise against the
> *vanilla* force the director started from, not the live police count.

### There is no damage-taken window; the health ratio carries that load

The design document specified a sliding-window "damage taken" signal alongside
crew health. It is not implemented, and crew health ratio proxies it.

The case the derivative signal would catch and the level signal misses is
"took heavy damage, then healed". But in PAYDAY 2 that pattern means the crew
spent a finite resource -- a doctor bag charge, an armour bag, a medic bag --
and came out intact. Reading that as *pressure* would push the director toward
easing off at the moment the crew has just demonstrated it can cope, and the
genuine failure modes it is meant to catch (going down, going into custody) are
already carried by two dedicated components with heavier weights.

> Recorded as a deviation. Ratified, with the caveat that resource *depletion*
> -- not damage rate -- is the signal actually worth adding if live play shows
> a gap. That is a v1.x question and needs data, not a fourth guess.

### Dormancy is a stand-down, not a retry loop

Any unexpected engine shape makes `snapshot.collect` return nil, which sets
`session.dormant`. While dormant the director produces neutral multipliers and
stops reading the engine entirely; it re-arms at the next
`_begin_assault_task`. There is no retry, no backoff and no repeated logging --
one line, then silence. A mod that cannot read the game should get quieter, not
noisier.

### The diagnostic report reads the live pipeline

`selftest.report()` renders `controller.diagnostics()`, which returns the
result of `controller.multipliers()` -- the same call the hooks make. There is
no second copy of the pipeline to drift out of sync. The multipliers it hands
back are a *copy*, because `multipliers()` returns the shared read-only
`NEUTRAL` constant on every inactive path and a diagnostic must not be the
thing that corrupts it.

The tension state also records the pressure components it used, rather than the
report recomputing them from the current snapshot, so the report describes the
tick that actually happened.

## Known limits

- **Host only.** Clients are inert by design; pacing is a host-side decision
  and there is no network traffic to make it otherwise.
- **The tension model is analytic.** The constants in `config.lua` were derived
  from the model's intended behaviour and validated against scripted scenarios,
  not against a tuned corpus of real sessions. `test_design_laws` and
  `test_scenarios` fix the *shape*; the values themselves are the thing live
  play is expected to move.
- **Sustain is scaled once per assault**, at the transition into the sustain
  phase. A crew whose fortunes reverse mid-sustain is not re-evaluated until
  the next assault.
- **Difficulty modifiers that rewrite the same tweak fields** will interact.
  The mod restores what it changed, but it cannot order itself against another
  mod writing `force_pool` in the same frame.
