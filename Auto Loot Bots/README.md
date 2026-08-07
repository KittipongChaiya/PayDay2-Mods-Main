# Auto Loot Bots

A [SuperBLT](https://superblt.znix.xyz/) mod for **PAYDAY 2** that makes your AI
teammates automatically carry every loose loot bag to the current secure
destination — in **both Stealth and Loud**, with **no player commands**.

Bots continuously find unsecured bags, split the work so no two bots chase the
same bag, path in safely using the game's own navigation, pick bags up, and
deliver them to whatever drop-off the mission currently uses — escape vehicle,
loot drop-off zone, helicopter, zipline, or any mission-specific secure point.
They react to objective changes, reassign work when a bot goes down, resume
deliveries after combat, and never interfere with reviving players or with
orders you give your crew.

## Install

1. Install [SuperBLT](https://superblt.znix.xyz/).
2. Copy the **`Auto Loot Bots`** folder into your PAYDAY 2 `mods` directory:
   `.../PAYDAY 2/mods/Auto Loot Bots/`
3. Launch the game. Configure it under **Options → Mod Options → Auto Loot Bots**.

> **Host only.** Loot handling and AI are host-authoritative in PAYDAY 2, so the
> **lobby host** must run this mod. Clients don't need it; they'll see the bots
> carry and secure bags normally. A client-only install does nothing (by design).

## How it works

The mod adds a small controller that runs only on the host, only during a heist,
and only a few times per second (configurable). Each scan it:

1. **Finds loose bags** — every unsecured carry unit in the loot slot the game
   itself scans, filtered to bags that are on the ground, valuable, and not
   already carried or on a zipline.
2. **Finds available bots** — AI teammates that aren't downed, cuffed, carrying,
   reviving, or following an explicit order from you.
3. **Finds destinations dynamically** — the enabled *loot area triggers* the
   game uses to secure bags, plus loot-securing vehicles and bag ziplines. No
   per-map coordinates are hardcoded, so it works across vanilla and DLC heists.
4. **Assigns work** — each free bot reserves the nearest unclaimed bag (so two
   bots never target the same one) and is given a normal AI objective to walk to
   it. On arrival the bag is linked to the bot (the same attach the game uses
   when you hand a bot a bag), then the bot is sent to the nearest drop-off.
5. **Deposits** — at the drop-off the bag is handed to the mission's own secure
   logic, exactly as if a player had walked it in. A short verification secures
   it directly as a fallback if the trigger somehow misses it.

Everything is driven through vanilla systems — `TeamAIBrain` objectives,
`NavigationManager` pathfinding, `CarryData` linking, and `LootManager`
securing — so behaviour, animations and multiplayer sync all match the base
game. There are **no teleport hacks and no home-grown timers** driving the loot
flow.

### v2 — smarter coordination

Version 2 keeps every v1 primitive and layers a smarter brain on top:

- **Centralized scoring scheduler.** Instead of "nearest bag wins", every
  available-bot × deliverable-bag pairing is scored each scan by configurable
  weights — bag value, delivery efficiency, total distance, mission progression,
  escape availability and danger — and assigned globally best-first. Adjust the
  weights under *Behaviour priorities* in the options.
- **Adaptive multi-bot coordination.** One bag per bot, one bot per bag, re-scored
  every scan; downed/interrupted carriers hand their bag back to the pool and it
  is reassigned to the next-best bot — no idle bots, no duplicate targets.
- **Loot relay (opt-in).** On long routes a carrying bot can hand off to a closer
  teammate (`throw_bag`) to finish faster; direct carry is always preferred when
  competitive, and any hiccup falls back to direct.
- **Route-aware, cached pathfinding.** Coarse routes and nav lookups are cached
  and budgeted per scan to minimise recalculation; while Loud, routes through
  unsafe (enemy-held) areas are avoided when a safer one exists, and unreachable
  drop-offs are abandoned gracefully.
- **Broader dynamic discovery.** Drop-offs are re-read live every scan, so moving
  escape vans/boats/helis, ziplines and mid-heist objective changes are tracked
  automatically — still with no map-specific hardcoding.
- **Priority suspension.** Higher-priority duties (surviving combat, reviving
  players, player orders) always come first; loot jobs are only *suspended* and
  resume seamlessly afterwards.
- **Diagnostics.** An optional per-phase performance profiler and an in-world
  debug overlay (bot → target lines) for tuning and troubleshooting.

### v3 — autonomous logistics brain

Version 3 keeps every v1/v2 primitive and layers a modular, event-driven brain on
top. Nothing below replaces the stable systems — it builds on them.

- **Modular manager architecture.** Independent managers — *mission analysis,
  navigation, reservation, task scheduling, delivery, behaviour* (plus stats and
  diagnostics) — run through a shared registry and event bus, with a clean
  `register_behavior` / `registry:register` extension point for future work.
- **Predictive, globally-optimal planning.** Instead of greedy "best pair first",
  every free-bot × bag pairing is priced (value, efficiency, distance, mission,
  escape, danger, congestion) and solved as a globally optimal assignment
  (Hungarian algorithm). A lightweight predictor defers a long haul when a busy
  bot is about to free up nearer the bag (workload redistribution). Falls back to
  the proven v2 greedy scheduler for very large problems or on request.
- **Event-driven, not polling.** Vanilla hooks (alarm, secure, objective changes)
  feed an event bus that invalidates caches and re-plans on change; a light
  sampling tick remains only for position-derived signals. Static drop-off sets
  are cached so the mission isn't re-enumerated every scan.
- **Robust navigation.** Per-bot stuck detection with rate-limited recovery
  (re-issues only our own objectives — never fights vanilla or player orders),
  plus advisory path smoothing and route selection helpers.
- **Cooperative logistics.** Carriers re-path to moving escapes (vans/boats/helis),
  redistribute to a better drop-off when the mission changes, and — opt-in — stage
  loot forward on very long routes so a closer bot finishes the run.
- **Utility-AI behaviours.** Idle bots can (opt-in) assist combat, escort players
  or help clear a stuck teammate, chosen by utility with hysteresis. These are
  **off by default**, only act when a bot would otherwise be idle, and never
  override vanilla combat — looting and reviving always take priority.
- **Presets, statistics, self-test, hot-reload.** One-click tuning presets, a
  session statistics report, an in-game `self_test` invariant check, and live
  reloading of the settings file — all from the options menu.

### v4 — autonomous teammate (in progress)

Version 4 keeps every v1/v2/v3 primitive and layers a general teammate brain on
top. It is strictly additive and **inert until its modules are enabled**, so a
default heist still behaves like v3. Delivered so far:

- **Mission coordinator + task engine.** The v3 loot scheduler is generalised into
  a coordinator that assigns the globally-optimal *task* (not just a loot bag) to
  every free bot, over a shared **blackboard** (so no two bots chase one target)
  with a reusable task lifecycle (claim → run → release). Loot keeps flowing on its
  proven path; the coordinator adds new task types alongside it.
- **Capability probes + host-safe sync.** Each new module feature-detects the game
  API it needs and self-disables where it isn't supported, and every world change a
  bot makes is replicated to clients through one guarded sync choke point — so
  optional features never destabilise a lobby.
- **Threat assessment.** A live danger map (weighting specials like Bulldozers and
  Snipers) that the tactical assists read from — read-only and fail-safe.
- **Combat assistance.** Under fire, idle bots take nearby cover and regroup with
  the crew. Idle bots only, gentle repositioning only, always outranked by looting
  and reviving — vanilla combat is never overridden. On by default; toggleable.

Later phases (drill/ECM maintenance, objective interaction, tactical deployables,
stealth assistance) build on this same spine, feature-detected and off by default
where they affect balance.

### v5.7 — it does not fight, and it says so

Auto Loot Bots is a loot-logistics brain. As of 5.7 it makes **no combat
decisions** — no target selection, no engagement, no tactical positioning, no
combat planning. What it keeps is the survival behaviour bots need in order to
finish a haul: getting out of the open, rejoining the crew, avoiding unsafe
routes, and not starting a drill while standing in a firefight.

- **Bring your own combat AI.** A compatible combat mod registers what it can do,
  and Auto Loot Bots hands it exactly those decisions. Ownership is per
  capability: a mod that handles shooting does not switch off bots getting out of
  the open, because those are different jobs. See
  [`docs/COMBAT-API.md`](docs/COMBAT-API.md).
- **Loot work pauses, it does not stop.** While a combat AI has a bot, that bot
  takes no new loot work — but it keeps the bag it is carrying, keeps its
  reservation, keeps its place in a drill repair, and picks the same unfinished job
  back up when the fight ends.
- **A combat mod that crashes cannot take the heist with it.** Providers heartbeat.
  Six seconds of silence and Auto Loot Bots takes its bots back, resumes every
  haul, and carries on — with nothing dropped and nothing stranded.
- **With no combat mod installed, nothing changed.** Behaviour is identical to 5.6,
  which the test suite asserts by comparing the objectives issued for identical
  inputs.

### Safety & non-interference

- Bots obey the **vanilla availability gate**, so they will not abandon a revive
  or an order you gave them ("go here" / "stay") to go looting.
- With **Reviving Comes First** on, an empty-handed looter near a downed ally
  stops looting so it can revive; a bot already carrying a bag finishes its
  delivery first.
- If a carrying bot is downed or interrupted, its bag is recovered and reassigned
  to another bot; interrupted deliveries resume once the bot is free again.

## Options

Found under **Options → Mod Options → Auto Loot Bots**:

| Option | Default | Effect |
|---|---|---|
| Enable Auto Loot Bots | On | Master switch. |
| Active in Stealth | On | Allow carrying before the alarm. |
| Active in Loud | On | Allow carrying after the alarm. |
| Reviving Comes First | On | Free bots yield to revive downed allies. |
| Never Drop a Carry | Off | Carrying bots push through combat instead of bailing. |
| Only Standard Loot | Off | Only carry bag types the game already lets AI steal. |
| Skip Body Bags / Hostages | On | Don't carry the "being" carry type. |
| Max Looting Bots | 0 (all) | Cap how many bots loot at once. |
| Scan Interval | 0.4 s | How often the mod re-scans (performance throttle). |
| Revive Priority Range | 2500 | How far a bot will divert to revive. |
| Loot Relay (Chaining) | Off | Opt-in bot-to-bot handoff on long routes. |
| Avoid Danger (Loud) | On | Prefer drop-off routes out of enemy-held areas. |
| Priority: Value / Efficiency / Distance / Objective / Escape / Safety | 0.6 / 0.6 / 1.0 / 1.5 / 0.8 / 1.0 | Scheduler scoring weights (0 disables a factor). |
| **Presets** | — | One-click Balanced / Aggressive Looter / Cautious / Stealth Priority / Max Performance tuning bundles. |
| Globally Optimal Assignment | On | Optimal matching each scan; off falls back to nearest-first. |
| Predictive Redistribution | On | Defer a long haul when a bot frees up nearer the bag. |
| Priority: Spread Out | 0.5 | How strongly bots avoid piling onto one drop-off. |
| Forward Staging (Relay Chains) | Off | Opt-in: drop loot at a safe forward point so a closer bot finishes long routes. |
| Idle Bots: Assist Combat / Escort Player / Clear Path | Off | Opt-in tactical roles for otherwise-idle bots; never override vanilla combat. |
| Threat Assessment | On | Build a live danger map (v4) the combat/navigation assists read. Read-only sensing. |
| Combat: Take Cover | On | Under fire, an idle bot in a hot spot relocates to safer nearby cover. Idle bots only. |
| Combat: Regroup | On | Under fire, an isolated idle bot moves back toward the crew. Idle bots only. |
| Reload Settings / Log Statistics / Run Self-Test | — | Actions: live-reload the settings file, log session stats, run the invariant self-test. |
| Performance Profiler | Off | Log per-phase scheduler timing. |
| Debug Overlay | Off | Draw bot → target lines in-world (host). |
| Log Level | 3 (Info) | Raise to 4 (Debug) to trace decisions in the log. |

Settings persist to `auto_loot_bots.txt` in your SuperBLT save directory. The mod
runs fine on defaults, so the menu is purely a convenience.

## Compatibility & performance

- **Combat-AI mods:** supported by design rather than by luck. Auto Loot Bots owns
  logistics and survival; a registered combat mod owns combat. Known teammate-AI
  mods are detected and named in the log even if they do not register. See
  [`docs/COMBAT-API.md`](docs/COMBAT-API.md).
- **Multiplayer:** fully compatible as host; clients need nothing.
- **Heists:** vanilla and DLC. Destinations are detected from the live mission,
  not hardcoded, so new/community heists that use standard loot zones work too.
- **Performance:** the heavy scan is throttled and every per-unit operation is
  guarded, so one odd unit can never break the tick. Raise **Scan Interval** if
  you want it even lighter.

## Diagnostics

The mod ships a structured logging and debugging layer that records what every
subsystem is doing, warns automatically when internal state goes wrong, and can
dump its full state at runtime.

On defaults it writes to the SuperBLT log only — **no files are created** — and
keeps the last 512 events in memory so a bug report can include them.

- **Bots doing nothing?** The log names the exact reason (mod disabled, not host,
  stealth/loud support off, no drop-off reachable).
- **Reporting a bug?** Options → Mod Options → Auto Loot Bots → Diagnostics →
  **Dump Everything**, then attach your SuperBLT log.
- **Want detail?** Raise **Log Level** to `DEBUG`, or filter to the subsystems you
  care about (`nav,jobs,scheduler`).

Full reference — every field, subsystem, setting and console command, plus the
cost model and its stated limitations: **[docs/LOGGING.md](docs/LOGGING.md)**.

## Troubleshooting

- **Nothing happens:** make sure *you are the host* and the mod is enabled for the
  current mode (Stealth/Loud). Set **Log Level** to Debug and check the SuperBLT
  log for `[Auto Loot Bots]` lines.
- **Bots ignore a specific bag:** if it's a body bag/hostage it's skipped by
  default (see *Skip Body Bags / Hostages*), and unreachable bags (off the
  navmesh) are skipped by design.

## Development & tests

The pure logic (assignment solver, cost model, path smoothing, staging,
caches, presets, event bus) has an offline unit suite that runs under the same
LuaJIT the game uses. It needs no game and no native Lua toolchain:

```
pip install lupa
python tests/run.py          # runs tests/run_tests.lua under bundled LuaJIT 2.1
```

Or, with a native LuaJIT, from the mod folder: `luajit tests/run_tests.lua`.
In-game, the options menu's **Run Self-Test** button checks runtime invariants
(managers registered, reservation/job consistency, valid settings, solver
sanity) and logs a PASS/FAIL report.

## Credits

Author: Claude. Built against the PAYDAY 2 AI, carry, navigation and loot
systems. Version 5.7.0-dev (in progress, on the stable 3.0.0 base).
