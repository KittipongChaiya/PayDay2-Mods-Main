# Architecture

## The shape

```
                    engine boundary
  vanilla  ──hooks──►  runtime/  ──►  negotiation/  ──►  levers/  ──►  vanilla
                       (impure)        (pure)            (act on
                                                          arguments)
```

One rule holds the design together: **`runtime/snapshot.lua` is the only module
that reads the live game.** Everything downstream of it takes a plain table and
returns numbers. That is why the entire decision — every weight, every cap, every
threshold — can be verified headless, and `tests/test_boundary.lua` enforces it
mechanically rather than trusting review.

## Modules

| Module | Purity | Responsibility |
|---|---|---|
| `log.lua` | pure | Leveled logger. Off by default; one integer compare per call site when off |
| `core/util.lua` | pure | Guarded primitives. Every engine read goes through `get`/`call`; every raw number through `num`, which is the one place a nil, NaN or infinity is stopped |
| `config.lua` | I/O | `SPEC` is the single source of truth for defaults, ranges, validation, the menu and the settings file |
| `core/session.lua` | pure | The only mutable state: spent leverage, the per-heist time budget, override ownership |
| `core/capabilities.lua` | pure | Feature probe. A missing method costs exactly the lever that needed it |
| `negotiation/weights.lua` | pure | What a hostage is worth. Unit types are a data table, not code |
| `negotiation/value.lua` | pure | Snapshot → leverage ∈ [0,1] |
| `negotiation/policy.lua` | pure | Leverage → four lever settings, with every cap applied |
| `runtime/snapshot.lua` | **impure** | The engine boundary |
| `levers/*.lua` | argument-only | Apply one setting to one vanilla value |
| `runtime/controller.lua` | impure | Orchestration at the vanilla boundaries |
| `runtime/hooks.lua` | impure | Eight SuperBLT hooks, feature-detected and guarded |
| `selftest.lua` | impure | Live invariant report |

## The hooks

Eight, all `PreHook`/`PostHook` so other mods still chain.

| Hook | Method | Does |
|---|---|---|
| `DNS_BeginAssaultPre` | `GroupAIStateBesiege:_begin_assault_task` | Extends the hesitation delay |
| `DNS_BeginAssaultPost` | same | Restores it; softens `assault_task.force` |
| `DNS_EndRegroupPost` | `GroupAIStateBesiege:_end_regroup_task` | Extends `next_dispatch_t`; safety restore |
| `DNS_HostageState` | `GroupAIStateBase:on_hostage_state` | Maintains the hostage registry |
| `DNS_SimStarted` / `DNS_SimEnded` | `GroupAIStateBase:on_simulation_*` | Session lifecycle; releases every override |
| `DNS_TradeUpdate` | `TradeManager:update` | 1 Hz gate → trade lever |
| `DNS_HostageTraded` | `TradeManager:on_hostage_traded` | Spends leverage — **pre**, see below |

## Four decisions worth explaining

### Why the anticipation lever brackets a tweak value

`_begin_assault_task` derives four things from one local: `phase_end_t`, the
hesitation flag, the VO delay, and the HUD anticipation bar. Adjusting the result
afterwards would desynchronise them — and the HUD one cannot be redone at all:
`HUDManager:setup_anticipation` has an `exists` guard, so a second call *clears*
the dialog schedule and inserts nothing, leaving the assault countdown silent.

So the lever adjusts the **input** instead: a pre-hook swaps in a longer
`hostage_hesitation_delay`, vanilla computes all four consistently, and a post-hook
puts the original back.

The bonus is **added to every entry** rather than scaling them, because vanilla
reads the leaf through `_get_difficulty_dependent_value`, which lerps between two
adjacent entries. The lerp of shifted endpoints is the shifted lerp — so the added
time is exactly the bonus at any difficulty ramp.

**Crash safety.** The pristine table is never mutated; a *new* table is installed
and the original object is parked in the session. `restore()` therefore only puts a
reference back, is idempotent, and is called from five boundaries — the post-hook,
the *next* pre-hook, regroup end, simulation start and simulation end. If the engine
throws inside the bracket, the next assault still starts from vanilla values.

### Why the trade lever reads `_trade_countdown` rather than the assault phase

The obvious signal for "the police are pushing" is `_task_data.assault.active`, and it
is wrong at both ends:

```
_begin_assault_task    active = true,  phase = "anticipation"   :414
                       -- the countdown is NOT touched; still ON
anticipation -> build  set_trade_countdown(false)               :501
... build / sustain / fade ...
assault ends           active = nil,   phase = nil              :586
                       -- the countdown is still OFF, all through regroup
_end_regroup_task      set_trade_countdown(true)                :760
```

`active` is true through the whole anticipation phase, where vanilla still has trading
**on** — so a lever keyed on it claims a value it never changed, and its release writes
`false`, disabling the negotiation the mod exists to extend. And `active` is nil through
regroup, where vanilla still has trading **off** — so releasing there "because the
assault is over" leaves the override silently in place for tens of seconds.

So the lever does not model the phase. It reads `TradeManager._trade_countdown` — the
same field that gates the decrement on every peer (`trademanager.lua:213`) — and only
claims when vanilla has already turned trading off. The claim is then self-evidently a
change, which is what keeps the broadcast edge-triggered.

Handing back has two forms, because vanilla has two ways of taking the value back:
`release()` from the 1 Hz tick restores the off state; `hand_back()` at
`_end_regroup_task` and simulation start/end drops the claim and writes **nothing**,
because vanilla has just set the value itself.

### Why the spend hook is a *pre* hook

`TradeManager:on_hostage_traded` returns without trading when a respawn callback is
already pending or a trade is in progress (`trademanager.lua:943-945`), and
`coplogictrade` fires it once per hostage on trade-animation completion. A PostHook runs
regardless of that early return, so a second hostage arriving inside the 2-second
`Respawn_criminal_on_trade` window charged leverage for a trade that never happened. The
hook is therefore PRE, and repeats vanilla's own guard before spending.

### Why the anticipation swap is skipped with no hostages

Vanilla reads `hostage_hesitation_delay` only inside `if self._hostage_headcount > 0`
(`groupaistatebesiege.lua:430`), but leverage can be non-zero from converted cops alone.
Applying the swap there would change nothing the engine reads and still charge the
per-heist budget — spending the ceiling on delay that was never bought.

### Why every override is released *before* `S.reset()`

`GroupAIStateBesiege:init` does `self._tweak_data = tweak_data.group_ai[group_ai_state]`
(line 12) — it assigns the shared global table, it does not copy it. An override still
held when a heist boundary resets the session therefore leaks into `tweak_data` for the
rest of the process: the next `apply()` reads the already-extended array as if it were
pristine and adds the bonus again, and the drift survives the mod being switched off.
Both lifecycle handlers go through one `release_all_overrides()` for that reason;
`on_simulation_started` used to reset without it.

### Why the trade lever never touches `respawn_penalty`

Making trades cheaper by shortening the custody timer looks like the obvious lever
and is a desync bug: `TradeManager:update` decrements `respawn_penalty` on *every*
peer, from each peer's own copy. A host-side change would drift every client's
displayed custody timer.

`set_trade_countdown`, by contrast, broadcasts itself to peers
(`send_to_peers_synched "set_trade_countdown"`), and it is the flag that gates the
decrement on all of them. Driving that one flag host-side keeps everyone in step —
so it is the only thing the lever touches, edge-triggered so a steady state
produces zero broadcasts.

## No polling

There is no `GameSetup:update` hook and no timer. Leverage is computed only at
boundaries vanilla already reaches. The single per-frame hook —
`TradeManager:update` — early-outs on three conditions before a 1 Hz gate, and is
not installed at all when the trade lever is off.

Spent leverage decays with time, and is resolved **lazily at read time** from
`now - spend_t` rather than being ticked.

## Determinism

No `math.random`, no wall-clock time (`tests/test_boundary.lua` checks). The
hostage registry is keyed by opaque engine keys whose `pairs()` order is not stable,
so the specials cap iterates a **sorted** name list — otherwise the same game state
could produce different snapshots between runs.
