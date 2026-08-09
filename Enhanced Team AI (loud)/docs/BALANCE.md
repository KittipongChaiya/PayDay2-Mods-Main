# Balance

## The line

**Better decisions, not better numbers.**

A bot must not shoot faster, straighter or further than vanilla, must not see
what it has not detected, and must not gain an ability it did not have. All this
mod changes is *which* of the things a bot can already do it chooses to do.

That is easy to state and easy to break by accident — one line touching
`tweak_data` would do it, and it would look reasonable in a diff. So the line is
a test: [`tests/test_balance.lua`](../tests/test_balance.lua) reads every source
file and fails the build on any of:

| Prohibited | Because |
|---|---|
| Assigning into `tweak_data` | Damage, health, accuracy, spread, detection range, reload speed. And it is global — it would buff the police too |
| Naming `CopActionShoot`, `_spread`, `_falloff`, `focus_delay`, `aim_delay`, `autofire_rounds` | The shooting model. Reaching in here is the difference between a tactics mod and an aimbot |
| `World:raycast`, `check_visibility`, `AI_visibility`, `get_mask` | Perception is the engine's job |
| `set_position`, `warp`, `set_rotation`, `action_request` | Bots walk there like everyone else |
| Any network call | Nothing to desync |
| `managers.achievment`, `award`, `statistics` | Not ours to touch |
| `TODO`, `FIXME`, `XXX`, `PLACEHOLDER` | Ship it or delete it |

## The perception rule

`world/threats.lua` gathers threats **exclusively** from each bot's own
`brain()._logic_data.detected_attention_objects` — the same table vanilla reads
when it picks a target.

The mod never consults a global enemy list, never raycasts, never asks the group
AI who is alive. If an enemy has not been perceived by a bot, it does not exist
to the mod, and no amount of clever scoring downstream can conjure it into a
decision.

The one thing the mod does that a single bot could not: it **merges the crew's
pictures**. Bot A's contact is visible to bot B's planner. That is not a wallhack
— it is what three humans on voice chat do for free, and it is the only
information advantage the mod grants.

## Where the improvement actually comes from

None of this is a stat change. In rough order of impact:

1. **Concentration.** Three rifles on one enemy kills it three times faster,
   which removes its damage output three times sooner. No bot fires faster; they
   just stop spreading fire across three targets. This is the single largest
   effective change in the mod.
2. **Threat ordering.** Dealing with the Bulldozer before the patrolman is worth
   more than any accuracy buff would be, and costs nothing. Specials are
   identified by `char_tweak.priority_shout`, the engine's own criterion for
   "worth shouting about" — not by `is_very_dangerous`, which
   `coplogicbase.lua:795` sets for Tasers and Cloakers only and which therefore
   misses every Bulldozer, sniper and medic.
3. **Burst discipline.** Vanilla re-picks targets freely every detection cycle
   and throws away the spin-up each time. Not switching mid-burst recovers real
   damage that was already being generated.
4. **Answering incoming fire.** Whatever is shooting at the crew is, by
   definition, what is hurting it fastest.
5. **Protection.** A downed teammate is a guaranteed loss of a quarter of the
   crew's firepower. The engine already publishes a revive special objective for
   them; what stops it being taken is the enemy standing over the casualty, so
   that is what gets promoted.

## Deliberate self-limits

- **Cover is one-directional.** The mod can talk a bot into cover vanilla would
  not have taken; it can never talk one out of cover vanilla wanted. A mod that
  makes bots less safe than vanilla is a nerf, and it would be blamed for failed
  runs.
- **The mod issues no objectives.** Where the engine already has a system —
  reviving, travelling, special objectives — the mod feeds it rather than
  competing with it.
- **Specials bypass the threat cap, ordinary cops do not.** Budget pressure must
  never be the reason a Bulldozer goes unnoticed — but it also must not become a
  way to track more enemies than the cap allows.
- **The reaction value is never raised.** The mod chooses targets; it does not
  make bots more aggressive than the engine decided they should be.
- **A player's shout always wins**, and so does mission scripting. The mod is not
  entitled to override either.

## Profiles

A profile changes tuning numbers only. It can never switch a behaviour off —
those toggles belong to the player, and a preset silently disabling one would be
a nasty surprise. `tests/test_profiles.lua` enforces this, along with the rule
that switching profiles leaves nothing behind from the previous one.

| | Conservative | Balanced | Tactical |
|---|---|---|---|
| Focus strength | 0.25 | 0.60 | 0.85 |
| Burst discipline | 1.2 s | 0.8 s | 0.5 s |
| Threat horizon | 1800 | 2500 | 3200 |
| Protection radius | 700 | 900 | 1100 |
| Tracked enemies | 16 | 24 | 32 |

Conservative is close to vanilla independence with the rough edges off. Balanced
*is* the schema defaults — the defaults stay the single source of truth rather
than being duplicated in a preset.
