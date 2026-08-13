# Combat AI compatibility

Auto Loot Bots handles loot, drills, ECMs and objectives. **It does not make combat
decisions.** If your mod does, it can register as a combat provider and Auto Loot
Bots will hand bots over when they are in danger and take them back when the fight
is done — with their bags, their reservations and their unfinished work intact.

Nothing here is required. With no provider registered, Auto Loot Bots keeps the
minimal survival behaviour it has always had.

---

## Quick start

```lua
-- Once, after Auto Loot Bots has loaded (it is a `priority: 10` BLT mod).
if AutoLootBots and AutoLootBots.combat_ai then
	AutoLootBots.combat_ai:register_provider{
		id           = "my_combat_mod",
		name         = "My Combat Mod",
		api_version  = 1,
		capabilities = { "engage", "target_selection" },

		on_suspend = function(bot, resume_point)
			-- The bot is yours. `resume_point.kind` says what you interrupted.
		end,
		on_resume = function(bot, resume_point)
			-- Auto Loot Bots is taking it back. Stop steering it.
		end,
		is_busy = function(bot)
			return my_bot_is_mid_firefight(bot)   -- true blocks the resume
		end,
	}
end

-- Then, from your own update loop, every second or two:
AutoLootBots.combat_ai:heartbeat("my_combat_mod")
```

**The heartbeat is not optional.** It is the only way Auto Loot Bots can tell
"busy" from "crashed". Stop sending it and your capabilities revert within
`combat_heartbeat_timeout` (default 6 seconds) — see [Failure](#failure).

---

## Capabilities

The vocabulary is **closed**. A provider declaring anything not on this list is
rejected outright, with the offending name in the log. That is deliberate: a typo
would otherwise register silently, own nothing, and present in-game as a mod that
looks installed and does nothing.

| Capability | Meaning | Claiming it replaces |
|---|---|---|
| `engage` | deciding to fight, and how | nothing yet — reserved for the Crew Brain's engagement policy (v5.8+) |
| `target_selection` | choosing and prioritising targets | the Crew Brain's focus fire (v5.8) |
| `suppression` | suppressing fire on a position | nothing of ALB's |
| `flanking` | manoeuvring around an enemy | nothing of ALB's |
| `advanced_positioning` | tactical cover, firing angles, sightlines | the Crew Brain's firing positions (v5.8) |
| `combat_planning` | multi-step plans and squad tactics | nothing of ALB's |
| `retreat` | moving a bot out of danger | ALB's `hold_cover` |
| `regroup` | bringing an isolated bot back to the crew | ALB's `regroup` |
| `assist` *(deprecated)* | moving toward an ally under fire | ALB's `assist_combat` |
| `escort` *(deprecated)* | staying near a player | ALB's `escort_player` |

Since v5.8 Auto Loot Bots ships its own tactics layer (the Crew Combat Brain)
behind the same ownership rules: it is the built-in default, it never competes
on priority, and a capability you claim is yours outright — registration takes
one lifecycle tick to promote your provider, and from the scan ownership flips
the brain steps aside for exactly that capability, taking it back when you
unregister or fail.

**Ownership is granular.** Declaring `engage` does not switch off Auto Loot Bots'
survival behaviour — you have said *"I decide how to fight"*, not *"stop keeping
your bots alive"*. If your mod also handles getting bots out of trouble, declare
`retreat` and ALB's version steps aside; if it does not, leave it out and ALB will
keep doing it under you. Claim only what you actually implement.

**`engage` is the delegation trigger.** Auto Loot Bots suspends a bot's logistics
only for the provider that owns `engage`. A provider that owns only `retreat` has
replaced a behaviour; it has not taken responsibility for the bot.

Since v5.8, claiming `engage` alone leaves the Crew Brain's focus fire (and its
firing positions) active underneath you — `target_selection` and
`advanced_positioning` still belong to the built-in until you claim them. Under
v5.7 there was no built-in tactics layer, so `engage` alone implied vanilla
targeting under your engagement decisions; claim `target_selection` to take the
crew's aim away from the brain.

---

## Definition fields

| Field | Required | Notes |
|---|---|---|
| `id` | yes | unique string; re-registering the same id replaces cleanly |
| `name` | yes | shown in the log |
| `api_version` | yes | `1` today; refused if unsupported |
| `capabilities` | yes | non-empty, no duplicates, all from the table above |
| `priority` | no | default `100`; only breaks ties between two healthy claimants |
| `heartbeat_interval` | no | informational |
| `enabled` | no | `fn() -> bool`; your own runtime switch |
| `wants_control` | no | `fn(bot, state) -> bool`; see below |
| `on_suspend` | no | `fn(bot, resume_point)` — the bot is yours |
| `on_resume` | no | `fn(bot, resume_point)` — hand it back |
| `is_busy` | no | `fn(bot) -> bool` — true blocks a resume |
| `on_revoke` | no | `fn(reason)` — you lost your capabilities |
| `on_retire` | no | `fn(reason)` — unregistered, or the heist ended |

Every callback is optional and every one is `pcall`-guarded. Three consecutive
throws from any of them fails your provider.

### `wants_control(bot, state)`

Your first refusal on every bot. `state` carries `danger` (a number), `level`
(`"safe"`/`"low"`/`"medium"`/`"high"`) and `resume_point`.

If you do not implement it, Auto Loot Bots falls back to its own danger policy:
suspend at or above `combat_suspend_danger`. It is guessing in that case — you know
things it cannot, such as whether this particular bot is about to be flanked.

Return `true` and the bot is yours even in total calm. Return `false` and it is
never taken, however hot it gets.

---

## Resume points

`on_suspend` and `on_resume` receive a plain table describing what was interrupted.
Always present, always with a `kind`.

| `kind` | Meaning | Extra fields |
|---|---|---|
| `idle` | nothing in progress | — |
| `loot_pickup` | walking to a reserved bag | `job_id`, `bag_key`, `phase` |
| `loot_deliver` | carrying a bag to a drop-off | `job_id`, `bag_key`, `dest_kind`, `attempts` |
| `loot_await_dest` | carrying with nowhere to secure yet | `job_id`, `bag_key` |
| `loot_staging` | carrying to a forward staging point | `job_id`, `bag_key` |
| `interaction` | working a mission object | `instance_id`, `definition`, `target_key`, `state` |

A `loot_deliver` bot is holding money. If your mod is deciding whether to push it
somewhere dangerous, that is worth knowing.

---

## Reading state

`AutoLootBots.api` is the **only** supported surface. Everything else — `ALB.jobs`,
`ALB.blackboard`, `ALB.suspension`, `ALB.interaction` — is internal and will change
without notice.

```lua
local api = AutoLootBots.api

api.version()               -- { api = 1, mod = "5.7.0-dev" }
api.mission()               -- in_heist, mode, loud, loose_bags, destinations, escape_available
api.crew()                  -- one row per AI teammate
api.bot(unit)               -- one row
api.tasks()                 -- live loot jobs
api.reservations()          -- { bags = {...}, claims = {...} }
api.interactions()          -- live drill/ECM instances
api.carried()               -- who is holding a bag right now
api.resume_point(unit)      -- what this bot would go back to

api.danger()                -- { level, intensity, elevated }
api.danger_at(pos)          -- instantaneous
api.sustained_danger_at(pos)-- with memory
api.predicted_danger_at(pos)-- projected along tracked enemy velocities
api.advantage_at(pos)       -- positive where friendlies outweigh enemies
api.tension_at(pos)         -- contested, as opposed to enemy-held
api.line_of_sight(a, b, assume_when_unknown)
api.enemies()               -- the snapshot ALB already pays to build
```

Two rules the API follows, which you can rely on:

- **Every answer is a fresh table of plain values.** Mutating what you were handed
  cannot affect Auto Loot Bots.
- **The API speaks in units, not keys.** Pass the unit you already have; rows come
  back with a `unit` and a `key` that is a **string**, safe to log, sort and use as
  a table key. No raw engine key ever escapes.

`api.enemies()`, `api.advantage_at()`, `api.tension_at()` and `api.line_of_sight()`
exist purely for you. Auto Loot Bots consumes none of them — it selects no targets
and ranks no enemies.

---

## Controlling logistics

```lua
local token = api.request_suspend(unit, { reason = "flanking", provider = "my_combat_mod" })
api.release_suspend(token)

local token = api.suspend_crew({ reason = "assault wave", provider = "my_combat_mod" })

api.release_all_for("my_combat_mod")   -- shutting down cleanly
api.is_suspended(unit)                 -- -> bool, reason, provider
```

You normally do not need these: the bridge suspends and resumes for you based on
`wants_control` and the danger policy. They exist for a provider that wants
explicit control over the timing.

**Always pass `provider`.** It is what lets Auto Loot Bots clean up after you.

Suspension is reference counted: releasing your token does not resume a bot
somebody else is also holding.

---

## Failure

Auto Loot Bots assumes your mod will break at some point, and is built so that when
it does, nothing of the player's is lost.

| What happens | How it is noticed | Result |
|---|---|---|
| You stop heartbeating | silence past `combat_heartbeat_timeout` | capabilities revert, holds released |
| A callback keeps throwing | 3 consecutive strikes | same |
| You hold a bot past `combat_hold_max` (30s) | contract violation | the bot is taken back, provider failed |
| You unregister | immediate | same |
| The heist ends | immediate | every provider retired |

In every case, in the same scan: your capabilities go back to the built-in
provider, every suspension token you held is released, every bot resumes its
unfinished work with its bag still carried and its reservation still held, and every
frozen interaction continues with the clock it had when the fight started.

Coming back is deliberately gradual. A failed provider that starts heartbeating
again enters **probation** and must serve three clean beats before owning anything.
Without that, a provider failing intermittently would take and lose combat every few
seconds and bots would flip between two brains mid-fight — worse than either brain
alone.

`on_revoke(reason)` tells you it happened. Reasons: `heartbeat_timeout`,
`contract_violation`, `callback_strikes`, `contract_invalid`.

---

## Detection without registration

Auto Loot Bots also recognises a handful of known teammate-AI mods by folder name
(`lua/providers/detect_db.lua`). That earns a log line and nothing else.

**Detection never causes delegation.** Auto Loot Bots cannot hand a bot to something
with no `on_suspend` and no heartbeat — there would be no way to get the bot back.
It also cannot switch off survival behaviour: the strongest thing a database entry
can do is quietly withdraw the two *deprecated* capabilities, and a test enforces
that cap. A guess about somebody else's mod must never be able to stop bots getting
out of the open.

If your mod is listed and you want real delegation, register.

---

## Player-facing settings

| Setting | Default | Effect |
|---|---|---|
| Use an external combat AI | on | master switch for all delegation |
| Pause loot work during combat | on | suspend logistics while you have a bot |
| Pause at danger level | 2.5 | the fallback policy when you have no `wants_control` |
| Resume delay | 2.0s | calm required before work resumes |
| Combat AI timeout | 6.0s | your heartbeat deadline |

A player can turn delegation off entirely. Handle `on_revoke` and stop steering.

---

## Versioning

`api_version` tracks the **contract**, not the mod. It moves only when a shape here
changes incompatibly; new optional fields do not move it. Check
`AutoLootBots.api.version().api` if you want to branch on it.
