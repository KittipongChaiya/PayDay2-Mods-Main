# Migration to 5.7

## For players

**Nothing changes.** If you have no combat-AI mod installed, 5.7 behaves exactly as
5.6 did — same bots, same bags, same decisions. `tests/test_combat_invariant.lua`
asserts that directly, by comparing the objectives issued for identical inputs.

Your saved settings carry over untouched. Every option you had is still there under
the same name.

### What is new in the options menu

| Setting | Default | What it does |
|---|---|---|
| Use an external combat AI | on | lets a compatible combat mod make combat decisions for your bots |
| Pause loot work during combat | on | pauses a bot's loot job while that mod is fighting with it |
| Pause at danger level | 2.5 | how dangerous it must get before that happens |
| Resume delay | 2.0 | seconds of calm before the bot picks its job back up |
| Combat AI timeout | 6.0 | how long that mod may go quiet before Auto Loot Bots takes its bots back |
| Don't start work under fire | on | bots won't *begin* a drill or ECM while standing somewhere dangerous |
| Legacy combat assists | on | keeps the two deprecated behaviours below available |

The first five do nothing at all unless a combat-AI mod is actually installed and
registered.

### Deprecated: Assist Combat and Escort Player

These two were combat decisions — moving toward an ally under fire, shadowing a
player because the ground around them is unsafe. Auto Loot Bots no longer makes
those, so they are now marked deprecated.

They still work. Both keep their own settings, both are still off by default, and
the new *Legacy combat assists* switch (on by default) keeps the whole category
available. If you had one switched on, it stays on and behaves as before.

They will be removed, but not before there is somewhere to go: the condition is
that a combat-AI mod exists which registers the `assist` and `escort` capabilities,
and that this document has shipped in a tagged release naming it. Taking a feature
away with no replacement is just breaking your game.

If such a mod is installed and claims those capabilities, the built-in versions
switch themselves off automatically — you do not need to do anything.

---

## For mod authors

### If you wrote a combat AI

See [`COMBAT-API.md`](COMBAT-API.md). In short: register a provider, declare the
capabilities you actually implement, send a heartbeat, and Auto Loot Bots will hand
you bots when they are in danger and take them back afterwards with their bags and
reservations intact.

### If you read `ALB.combat`

It still works. Every function forwards to its new home and logs where to go
instead, once per session.

| Old | New |
|---|---|
| `ALB.combat.centroid` | `ALB.survival.crew_centre` |
| `ALB.combat.pick_cover` | `ALB.survival.retreat_point` |
| `ALB.combat.spread_point` | `ALB.placement.spread_point` |
| `ALB.combat.spread_index` | `ALB.placement.spread_index` |
| `ALB.combat.separate` | `ALB.placement.separate` |
| `ALB.combat.is_elevated` | `ALB.danger.is_elevated` |

`pick_cover` was also renamed. It never evaluated cover: it compares a danger
scalar over candidate points, with no sightlines and no notion of a position being
good to shoot from. `retreat_point` says what it does.

The shim is removed once this document has shipped in a tagged release and no known
consumer still reads `ALB.combat`.

### If you read anything else internal

`ALB.jobs`, `ALB.blackboard`, `ALB.suspension`, `ALB.interaction`, `ALB.threat`,
`ALB.influence` and the manager tables are internal and always were. Use
`AutoLootBots.api` — it is stable, versioned, and hands back plain tables you cannot
accidentally corrupt.

---

## What moved, and why

| Was | Is | Reason |
|---|---|---|
| `lua/combat.lua` | deprecation shim | it held four things, none of which was a combat decision |
| `lua/behaviors/combat.lua` | `lua/survival/behaviors.lua` | `hold_cover` and `regroup` are self-preservation, not combat |
| `lua/behaviors/tactical.lua` (assist, escort) | `lua/providers/deprecated.lua` | those two *are* combat decisions |
| `lua/behaviors/tactical.lua` (clear_path) | unchanged | unblocking a route is logistics |
| danger lookups in 5 modules | `lua/intel/danger.lua` | five places decided what "dangerous" meant, and two could disagree in one scan |
| navmesh snap in 2 modules | `lua/nav/placement.lua` | the same fix had been written twice |

**There is no `lua/combat/` directory.** The file tree states that Auto Loot Bots
does not own combat.

---

## Behaviour changes

Three, all deliberate, none observable on a stock install.

**1. The mission plan no longer contains `defend`.** The planner used to insert a
`defend` step at high threat, and `teamwork` mapped it to an ANCHOR role. Nothing
ever executed either — the arbiter's own header documented that the goal had no
consumer. Deciding to hold ground is combat planning, so it is gone. The threat
level is still published in `mission_plan:state()` and through `ALB.api.danger()`,
which is a better answer than a step nobody runs.

**2. Interactions do not start in a hot spot** (`interaction_danger_pause`, on by
default). A bot that walks to a drill mid-firefight, crouches and holds still is a
bot that dies next to a drill it never fixed. Work already under way is unaffected.

**3. Deprecated behaviours yield to a provider.** If a combat-AI mod claims `assist`
or `escort`, the built-in versions are withdrawn from the utility contest entirely
rather than merely outranked — an outranked behaviour still runs whenever the other
mod happens not to act, which is how two systems end up steering one bot.

---

## Verifying a build

```bash
cd "Auto Loot Bots"
python tests/run.py          # 1147 assertions, all green
```

In game, hosting one loud heist:

1. **Stock install.** Bots loot exactly as before. `AutoLootBots:self_test()` reports
   `v5.7 core present` with no detail — survival is served by the built-in provider.
2. **With a stub provider.** From the console:
   ```lua
   AutoLootBots.combat_ai:register_provider{ id = "stub", name = "Stub",
     api_version = 1, capabilities = { "engage" } }
   ```
   then heartbeat it periodically. Under fire, bots stop taking loot work and keep
   their bags. `AutoLootBots.dbg:all()` shows the suspensions and who holds them.
3. **Kill the stub's heartbeat mid-fight.** Within six seconds the log reports the
   provider failed, every bot resumes its haul, and no bag is dropped.
