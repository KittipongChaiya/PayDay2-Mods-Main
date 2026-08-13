# Changelog

All notable changes to **Auto Loot Bots**. This project layers each version on
the previous one — stable systems are extended, not replaced.

## 5.8.0-dev — The Crew Combat Brain (in progress)

Auto Loot Bots grows its own combat tactics — as the built-in default provider,
so every promise the v5.7 provider API makes to external combat-AI mods still
holds: register, claim a capability, and the brain steps aside for exactly that
capability — from the scan ownership flips, one lifecycle tick after
registration promotes the newcomer.

### Added
- **The Crew Combat Brain** (`lua/combat_ai/`). Phase 1 of three (tactics, then
  stats, then maneuvers/special actions — see
  `docs/superpowers/specs/2026-08-13-combat-system-design.md`).
- **Focus fire** (`lua/combat_ai/targeting.lua`, `lua/combat_ai/brain.lua`).
  Each scan the brain elects one crew focus target — specials first (cloaker,
  taser, dozer, medic, sniper), closer first, with hysteresis so the crew's aim
  does not flip between comparable threats. A guarded wrap of
  `TeamAILogicIdle._get_priority_attention` (the one choke point every team-AI
  logic state consults) swaps the elected target in when the bot can genuinely
  fight it: identified, verified line of sight, combat reaction, inside the
  engagement range. Any error restores vanilla aim.
- **Firing positions** (`lua/combat_ai/positioning.lua`). A `combat_position`
  behaviour on the existing utility manager: idle bots in a hot fight move to
  points with a verified sightline to the focus target, friendly ground and low
  danger. Utility capped at 35, under `hold_cover`'s 45 ceiling — the two can be
  comparable at moderate danger, but a bot standing in genuinely hot fire sees
  `hold_cover` outbid this and gets out first, finding angles second. Serves
  `advanced_positioning` and withdraws the moment an external provider claims it.
- Menu: Crew Combat Brain master toggle, focus fire, firing positions,
  engagement range — all on by default, tuned for Death Sentence.

### Changed
- **`engage`, `target_selection` and `advanced_positioning` are now servable by
  the built-in provider** (`providers/contract.lua`). Ownership still defaults
  per capability and an external claimant still wins outright; what changes is
  that an unclaimed core capability now falls to the Crew Brain instead of
  being unserved. `suppression`, `flanking` and `combat_planning` remain
  unserved until Phase 3 implements them.
- The combat bridge is intentionally unchanged: it stands down when the
  built-in owns `engage`, so the brain never pauses logistics — bots fight when
  vanilla decides they fight, only better aimed and better placed.

## 5.7.0-dev — Combat decoupling and external combat-AI compatibility (in progress)

Auto Loot Bots stops owning combat. Everything that decides *how to fight* — target
selection, tactical engagement, advanced positioning, combat planning — moves behind a
capability-based provider interface that another mod can claim. What stays is what a loot
brain actually needs: logistics, and the survival safety that keeps a bot alive long
enough to finish a haul.

With no combat-AI mod installed, behaviour is identical to 5.6. See
[`docs/MIGRATION-v5.7.md`](docs/MIGRATION-v5.7.md) and
[`docs/COMBAT-API.md`](docs/COMBAT-API.md).

### Added
- **Combat provider architecture** (`lua/providers/`). An external combat-AI mod
  registers what it can do, and Auto Loot Bots hands it the matching decisions.
  Ownership is per capability from a **closed** vocabulary, computed as a lookup
  with the built-in provider as the default value rather than a list of overrides —
  so a capability nobody claims cannot fall through a gap. A mod declaring `engage`
  has said "I decide how to fight", not "stop keeping your bots alive": survival
  keeps running under it unless it explicitly claims `retreat` or `regroup`.
- **Provider lifecycle state machine** (`lua/providers/lifecycle.lua`). Seven states
  — unavailable, ready, active, suspended, failed, recovering, retired — as a pure
  `step(state, obs, cfg)` in the shape of `interaction/fsm.lua`. Replaces a priority
  sort, which answered "who should own combat" and none of the harder questions:
  what happens when a provider stops answering, throws, comes back, comes back and
  immediately fails again, or is switched off mid-heist. The invariant it buys is
  that **a provider which is not `active` owns nothing**, so its capabilities are
  back within the same scan. Recovery is on probation — three clean heartbeats —
  because a provider failing intermittently would otherwise flip bots between two
  brains mid-fight.
- **Heartbeat health monitoring** (`lua/providers/health.lua`). A provider reports
  liveness and per-capability health; silence past `combat_heartbeat_timeout`
  (configurable, 6s) revokes its ownership. Wall-clock budgets were the wrong
  measurement — they punish a provider genuinely fighting for a minute and ignore
  one that crashed in its first second. Also counts consecutive throwing callbacks,
  and observable contract breaches such as holding a bot for half a minute.
  **Revocation is atomic and non-stranding**: capabilities revert, every suspension
  token is released, every bag stays carried, every reservation stays held, and
  every frozen interaction resumes with the clock it had when the fight started.
- **Logistics suspension** (`lua/core/suspension.lua`). Reference-counted tokens
  tagged with the provider that asked, plus resume points contributed by the
  subsystems that own the state rather than read out of them. "Stop driving, keep
  everything" — the generalised form of what `priorities.lua` has done for revives
  since v1. Five enforcement points, each one line.
- **Public API** (`lua/api/`). The only supported surface for another mod: task,
  reservation, interaction, carried-loot and danger state, resume points, and
  interruption requests. Every answer is a fresh table of plain values, and the API
  speaks in units rather than engine keys, so nothing another mod receives can be
  used to corrupt internal state or crash a `table.sort`.
- **The combat bridge** (`lua/providers/bridge.lua`). Suspends a bot's logistics
  when a provider wants it, delegates, and resumes when the fight is over.
  Hysteresis is two thresholds rather than a timer on one, so a bot on the boundary
  does not start and stop hauling several times a second. It only exists while
  somebody owns `engage`: with no provider there is nobody to hand a bot to, so
  nothing is ever suspended.
- **Detection of known AI mods** (`lua/providers/detect*.lua`). Informs, never
  delegates — Auto Loot Bots cannot hand a bot to something with no `on_suspend`
  and no heartbeat. A curated database entry can only ever withdraw the two
  *deprecated* capabilities; a guess about somebody else's mod must not be able to
  stop bots getting out of the open, and a test enforces the cap.
- **Danger authority** (`lua/intel/danger.lua`). One definition of "dangerous",
  answering two genuinely different questions: `at()` (instantaneous — what is here
  now) and `sustained_at()` (with memory — what has been here recently). Five
  places used to pick a map and write their own fallback chain, and two of them
  could disagree about the same point in the same scan.
- **`docs/ARCHITECTURE.md`**, **`docs/COMBAT-API.md`**, **`docs/MIGRATION-v5.7.md`**.
- Boundary tests that check the architecture against the shipped source
  (`tests/test_contract_boundary.lua`), a provider-failure regression suite over six
  failure modes (`tests/test_provider_failure.lua`), and the two end-to-end
  invariants (`tests/test_combat_invariant.lua`).

### Changed
- **`lua/combat.lua` is now a deprecation shim.** It held four things and none of
  them was a combat decision: crew geometry, bot spacing, a danger-level test, and
  a "least-dangerous nearby point" query named `pick_cover`. They moved to
  `ALB.survival`, `ALB.placement` and `ALB.danger`; every old entry point still
  works and logs where to go instead, once per session.
- **`hold_cover` and `regroup` moved to `lua/survival/`.** They are
  self-preservation, not combat: neither selects a target, evaluates a firing
  position or decides to engage anything. Keeping them under a filename that said
  `combat` is a large part of how the mod ended up owning decisions it never set out
  to make. Descriptor ids and setting keys are unchanged.
- **`assist_combat` and `escort_player` are deprecated**, and moved to
  `lua/providers/deprecated.lua`. Both are combat decisions. They keep their
  settings and their behaviour, gain a category switch, and become unreachable when
  a provider claims `assist` or `escort` — withdrawn from the utility contest
  entirely rather than merely outranked, because an outranked behaviour still runs
  whenever the other mod happens not to act. Removal requires a published migration
  path first.
- **The navmesh centre-snap rule lives in one place** (`nav/placement.lua`). The
  behaviour manager and the interaction driver had each written their own copy.
- The mod version is now stated consistently in `mod.txt`, `ALB.VERSION` and this
  changelog, with a test asserting they agree. They had drifted three versions
  apart.

### Removed
- **`defend` and `hold_ground` from the mission plan**, and `STEP_ROLE.defend` from
  the teamwork layer. Deciding to hold ground is combat planning. Nothing ever
  executed either — the arbiter's own header documented that the goal had no
  consumer — so this changes no behaviour, only the honesty of the plan.

### Safety
- Bots no longer *begin* a drill repair or ECM placement while standing somewhere
  dangerous (`interaction_danger_pause`, on by default). Work already under way is
  unaffected; interrupting it would throw away the walk and the reservation for
  nothing.

## 5.0.0-dev — Hybrid AI, human-like cooperation (in progress)

v5 replaces purely reactive rules with a layered brain — perception, situational
awareness, planning, arbitration, teamwork, humanisation — built *on top of* the
v4 architecture rather than in place of it. Every layer is additive: sensing and
planning layers are read-only and on by default; anything that moves a bot stays
opt-in until validated in-game.

### Added
- **Seeded random source** (`lua/core/rng.lua`). The mod owns its generator
  instead of drawing from `math.random`, which PAYDAY 2 shares — using the global
  one would shift the sequence the game itself consumes. Seeded once per heist
  from the level id, so a run is reproducible from a flight-recorder dump.
  Per-bot substreams mean a bot joining or dying mid-heist does not re-roll
  everyone else's timing. Lehmer/MINSTD with Schrage's method: exact in a double,
  no `bit` dependency, identical on every platform the game ships on.
- **World model** (`lua/perception/world_model.lua`). One fused, immutable
  snapshot per scan — mode, threat, team rosters, loot progression, escape state,
  navigation readiness — published as the blackboard fact `world`. v4 asked the
  same questions several times per scan through separate guards, which could
  produce *different* answers within one scan; v5 answers them once. Pure
  `build()` for headless testing, with every engine read in `_gather()` guarded
  individually so a broken accessor degrades to an empty snapshot instead of
  taking the scan down.
- Self-test check for the v5 core, asserting the generator was actually seeded
  once a heist is running.

- **Influence map** (`lua/intel/influence.lua`). v4's danger reading is
  instantaneous: it flickers as units spawn and die, forgets a firefight the
  moment the last shooter drops, and cannot say where a Bulldozer will be by the
  time a bot walks there. This adds the three things a planner needs — *memory*
  (danger is smoothed and decays with a half-life), *prediction* (enemies are
  tracked between scans, so the map can be sampled where they are going), and
  *sides* (a friendly layer, so "contested" is distinguishable from
  "enemy-held"). Falloff is applied at sample time rather than stamp time, which
  keeps building the map O(enemies) instead of O(enemies × cells); the field is
  hard-bounded to the heaviest cells so cost and memory stay flat on a long heist.
- **Budgeted line of sight** (`lua/intel/visibility.lua`). Not a visibility
  model — a map-wide one is not affordable in single-threaded Lua, and a number
  nobody computed is worse than no number. Instead: a capped count of real
  raycasts per scan, cached with a TTL, answering only what the planner asks.
  Three-valued on purpose — clear, blocked, or **unknown**. Running out of budget
  returns unknown; it never degrades to "clear", because that would send a bot
  into a sniper lane on the strength of a check that never happened. `clear(a, b,
  assume)` forces the caller to write down which way it wants to be wrong.
- **Intent prediction** (`lua/intel/intent.lua`). The mod takes no player
  commands, which is only pleasant to play with if bots can work out what the
  crew is doing. Each scan every player is read as pursuing one goal — securing
  loot, reviving, fighting, advancing or idle — from carrying state, danger,
  proximity to a downed ally, and cross-scan speed. Explicitly heuristic: the
  engine exposes no player intent, so each prediction carries a confidence, and
  directly observed states (carrying) are distinguished from inferred ones.
- `threat:enemies()` — a read-only copy of the enemy snapshot with unit keys
  already resolved to strings, so consumers never touch the engine to identify a
  unit across scans.
- **Behaviour trees** (`lua/planning/bt.lua`). The utility selector picks *which*
  role a bot takes and is unchanged; this expresses structure *inside* a role,
  where "retreat if lethal, else regroup if isolated, else hold" is a priority
  cascade rather than three invented scores. A tree is data — nodes hold no
  per-run state, so one definition is shared by every bot and cooldowns live in
  the caller's context; had they lived on the node, one bot firing would put the
  whole crew on cooldown. Sequences and selectors are reactive (re-evaluated from
  the top each run) rather than resuming, so a bot cannot keep executing a branch
  whose precondition stopped being true. A throwing leaf reads as FAILURE, so a
  broken sensor costs one branch and the fallback below it still runs. The
  optional execution trace is what the v5 debugger renders as a tree view.
- **Hierarchical task decomposition** (`lua/planning/htn.lua`). Turns a goal plus
  the current state into an ordered list of concrete steps. An unknown task is
  treated as primitive rather than an error, so a module can contribute a step
  the domain has never heard of without registering anything; a task with no
  applicable method contributes nothing, because "there is nothing to do about
  this" is the normal answer, not a failure; and decomposition is hard-bounded
  and reports truncation, so a domain that expands into itself costs a short plan
  rather than a hung game.
- **Mission planner** (`lua/planning/mission_plan.lua`). Reads the world model
  and decomposes "run this heist" into ordered steps — revive, fix_drill,
  defend, collect_loot, deliver_loot, stage_loot, go_escape. **It issues
  nothing**: it publishes a plan and stops, and a test asserts it never reaches
  for bots, jobs or tasks. The anticipatory case is the point of it: with bags on
  the floor and nowhere to secure them yet, the plan is collect-then-*stage*
  rather than collect-then-deliver, moving loot forward so the run does not start
  from cold when an escape appears. The domain reasons only over counts and flags
  the world model already publishes, so it knows nothing about any particular
  heist.

- **Goal arbitration** (`lua/planning/arbiter.lua`) — **off by default**. v4 has
  two schedulers drawing from one pool of bots, and whoever runs first wins:
  the loot scheduler runs in the controller's schedule phase, the coordinator
  runs later, and a bot that just took a loot job is no longer offered. That
  ordering was never a decision — it is an accident of where the phases sit — and
  its consequence is that while there is loot on the floor a jammed drill can go
  unattended indefinitely. A bag is incremental; a jammed drill halts the heist.
  The arbiter decides how many bots each goal gets before either scheduler runs:
  every eligible goal is guaranteed one bot before any goal gets a second
  (anti-starvation), spare bots go to the highest marginal value, and no goal
  receives more bots than it has work for. Neither scheduler's internals change —
  each still solves its own assignment optimally within its pool.
  - Scored goals are only those something actually consumes: `loot` and `tasks`.
    "defend" is deliberately absent until V5.7 gives it a consumer, since
    allocating bots to a goal nobody reads would remove them from loot and hand
    them to nobody.
  - It never pre-empts a carrier. A bot mid-haul is not in the free pool and is
    never reassigned; making a bot drop a bag to press a button is a far larger
    behaviour change than this layer is meant to be. Revive already pre-empts
    loot through `priorities.lua`, which is the one case worth interrupting for.
  - It allocates *how many* bots, not *which*. The partition is deterministic by
    sorted key rather than position-aware, so the loot pool can get a bot that
    was standing next to the drill — a small quality loss against v4, and the
    reason this ships opt-in pending in-game validation.

- **Claim metadata** (`lua/core/blackboard.lua`). Claims now optionally carry
  *why* and *when* alongside *who* — `claim(res, owner, meta)` with
  `{intent, eta, since}`, plus `meta_of`, `touch`, `count_by`, `stale_claims`
  and `orphan_claims`. Entirely additive: every two-argument v4 call behaves
  exactly as before, and a claim carrying no metadata costs no allocation. Two
  refusals are deliberate — a claim with no timestamp is never reported stale
  (ageing v4's claims from an assumed zero would declare the whole system stuck
  on the first check), and `orphan_claims` returns nothing for an empty live set,
  because if the roster could not be read then *every* claim looks orphaned.
- **Teamwork layer** (`lua/managers/teamwork.lua`). Derives each bot's role from
  the mission plan (support / anchor / looter / scout) and publishes the map;
  flags bots holding more claims than the overload threshold; and releases
  resources still claimed by a bot that has left the crew. Roles and overload are
  published only — their consumers arrive in V5.5 and V5.7 — so nothing changes
  behaviour there. The reaping does act, but only correctively:
  `release_all_by` has existed since v4 and *nothing has ever called it*, so a
  claim made outside a task's `is_valid` lifecycle had no owner-level safety net
  at all. It refuses to act outside a heist, refuses when the roster is empty or
  unreadable, and requires an orphan to be confirmed across consecutive scans —
  a bot missing from one roster read is not a dead bot.

- **Deterministic interaction execution** (`lua/interaction/fsm.lua`,
  `lua/managers/interaction.lua`). v4 runs a mission-object task as one objective
  with a completion callback and a single coarse 30-second timeout — enough when
  everything works, badly under-specified when it does not. There was no way to
  tell "could not path there" from "arrived and the interaction failed" from
  "somebody else fixed it on the way"; the reservation was held for the whole
  timeout regardless; and a bot that went down mid-task kept its target locked
  until the clock ran out.
  - The same work is now an explicit machine — `IDLE → RESERVED → NAVIGATE →
    ACQUIRE → VALIDATE → BEGIN → ACTIVE → VERIFY → COMPLETED`, with `FAILED`
    reachable from every working state — so each case has a name, a bound and a
    defined exit. `step()` is pure, so all 24 transitions are tested directly.
  - **Failover is checked everywhere.** Losing the reservation, the bot or the
    target ends the instance from any working state *immediately*, so a downed
    bot releases its drill within a scan. Failover outranks the phase clocks, so
    the reported reason names the real cause.
  - **One cumulative bound on top of the per-phase ones.** NAVIGATE, ACQUIRE and
    VALIDATE hand back and forth when `at_position` flickers at the edge of the
    arrival radius, and every hand-off resets the per-phase clock — so per-phase
    bounds alone can never fire. A test oscillates 200 times and asserts the
    cumulative bound catches it.
  - **The work is re-checked before it is done, and verified after.** A bot that
    walked to a drill a player already fixed completes quietly instead of acting;
    and "I called the function" is not accepted as "it worked".
  - A definition is the whole integration: one table gets reservation, pathing,
    timeouts, failover, cooldown, cleanup and telemetry. Every terminal releases
    the claim and clears the bot's objective, a failed target goes on cooldown,
    and every ending is counted by reason — so "why do drills not get fixed" has
    an answer in the debug dump.
- **Drill repair and ECM deployment migrated onto the interaction driver.**
  Concretely, the drill restart is now *verified* rather than assumed: v4 called
  the restart and declared the task done, so a drill that did not actually resume
  — power still cut, a sequence that did not fire — went unnoticed and the bot
  walked away from a drill that was still broken. A bot going down mid-repair now
  frees the drill within a scan instead of at the 20-second task timeout, and a
  repair that failed puts the drill on cooldown instead of being immediately
  retried by the next bot. ECM is an **in-place** interaction — the bot deploys
  where it stands, so there is no travel phase — and still gains reservation
  (one placement at a time), failover, cooldown and telemetry. The coordinator
  now has no task types at all; it stays loaded and registered as the general
  optimal-matching framework for whatever registers next.
- **Autonomous recovery** (`lua/managers/recovery.lua`). The v4.1 watchdog is a
  good diagnostician that does nothing about what it finds — it names a leaked
  claim and then the player still has to notice the log and restart the heist.
  This repairs the two failures that can be fixed safely from inside the mod:
  a claim whose owner has stopped making progress (which locks a target for
  everyone), and a disagreement between the blackboard's two claim indexes
  (which makes a resource unreleasable by the owner who holds it).
  - **It never cancels a job, re-issues an objective, or moves a bot.** Those
    already have owners with their own bounds, and a second actor reaching into
    them produces exactly the two-things-fighting bug this mod keeps having to
    diagnose. Recovery releases *reservations* and repairs *indexes*; the systems
    that own the work then notice and re-plan on their own.
  - A v4 claim carrying no timestamp is never aged out, so this cannot touch work
    whose owner never opted into being tracked.
  - Every repair is rate-limited, counted and logged. A climbing
    `stale_claims_released` means something upstream is broken and this layer is
    papering over it — which is worth being able to see.
- **Humanisation** (`lua/human/persona.lua`, `lua/human/gate.lua`) — **off by
  default**. v4 bots are solvers: given the same situation they reach the same
  conclusion at the same instant and execute it perfectly, which is why a crew
  reads as machinery — four figures pivoting on the frame a bag hits the floor.
  A *persona* is the small bundle of numbers that makes one bot behave slightly
  unlike another, drawn from that bot's own substream of the per-heist generator
  so the same heist gives the same bot the same persona and a run stays
  replayable. The *gate* then stands between "the solver decided" and "the bot
  acts":
  - **Reaction** — an intention must be held for the bot's own reaction time
    before it is committed to, and changing your mind restarts the clock. A bot
    oscillating between two options simply pauses, which is what a person does.
  - **Stagger** — each bot reconsiders on its own period at its own phase, so a
    crew never re-decides in unison. This is the single biggest contributor to
    bots reading as machinery.
  - **Hesitation** — when best and second-best are within the bot's margin, the
    decision is treated as unsettled rather than won by a hair. Proportional, not
    absolute: five points is a coin toss between two 100s and a landslide between
    two 6s.
  - **Variation** — destinations are loosened within a small radius so bots
    gather *near* a point rather than onto it. Never vertically: a horizontal
    miss is recoverable, a vertical one puts a bot inside a floor.
  - `human_intensity` (0–100) scales every value, and **at 0 the behaviour is
    identical to 4.1.0** — the dial genuinely reaches off, which is asserted by
    tests rather than assumed.

### Fixed
- **Drills mounted on vault doors were unfixable** (user-diagnosed). Four separate
  faults, each of which alone was enough to strand a drill:
  - `nav.data_from_pos` used the strict nav lookup only. A thermal drill sits in a
    mission-controlled nav segment, so `create_nav_tracker(pos, false)` returned
    nil, the coordinator could not path a bot to it, and the repair silently never
    happened. It now retries with `allow_disabled = true`. (Strict first, so
    ordinary positions are unaffected and nothing routes through a disabled area
    unless there is no other answer.)
  - The drill's position was taken from the unit root, which on a door-mounted
    drill can float above the floor or sit inside the frame. It now prefers
    `interaction():interact_position()` — the point the game itself uses to decide
    whether a player is close enough, so it is reachable by construction.
  - `needs_attention` only looked at the jam flag. `TimerGui:update` returns early
    on `not self._powered` exactly as it does on `_jammed`, so a drill whose power
    the police cut is every bit as stopped — and the crew walked straight past it.
    Both states now qualify.
  - Discovery relied entirely on a lazily-installed `TimerGui:update` hook, so a
    drill already stopped when the module woke up was invisible forever. A
    throttled sweep of the interaction manager's registered units now backstops it.
- **Bots stuttered, fired in broken bursts and clustered/scattered in a loop
  with `hold_cover` on** (user-reported). Three compounding causes:
  - **The objective was re-issued every scan.** `_drive` calls the winning
    behaviour's `act()` on every scan, and `act()` calls `set_objective` — so the
    bot's objective was replaced four or five times a second while carrying an
    `action_duration` of 2.0. Its current action was cancelled and restarted
    before it could ever complete, which is exactly what start-stop walking and
    interrupted firing look like. An order is now withheld when the bot is
    already at the destination, or already on its way somewhere within
    `behavior_reissue_move` of it — but re-issued at once if our objective was
    revoked by combat or a player order.
  - **Every bot was sent to the same point.** `hold_cover` moves a bot to the
    safest *crew member's position*, and `regroup` to the crew centroid — one
    point in both cases. They converged, crowded, the point moved because they
    had moved, and they scattered. Bots are now distributed around a deterministic
    ring (`combat.spread_point` / `spread_index`); deterministic because a random
    offset would just trade a cluster loop for a jitter loop.
  - **…and the offset was then thrown away by the navmesh** (user-diagnosed).
    `nav.data_from_pos` returns the tracker's `field_position()`, which is a point
    *on* the mesh — and two requests inside one polygon come back as the **same**
    point. `_reposition` sent that straight to the bot, so every lateral offset
    computed upstream was discarded at the last step and the crew stacked anyway.
    Overlapping bots block each other's line of fire: the forward bot's hitbox
    eats the rear bot's shots, which in play looks like the rear bot deciding to
    stop firing. The requested horizontal position is now preserved and only the
    **floor height** is taken from the mesh. Reachability is still entirely the
    navmesh's call — `nav_seg` and `area` come from the lookup, and an offset that
    does not resolve at all still falls back to the exact position.
  - **Destinations are claimed within a scan.** The ring is deterministic, but two
    bots can still pick base points that land near each other and snap together.
    A destination within `behavior_cover_gap` (300) of one already taken is pushed
    laterally until clear (`combat.separate`), searching a fixed sequence of
    directions so the answer never changes between scans. Claims are keyed by bot,
    so a bot re-resolving in the same scan keeps its own spot instead of being
    pushed off it.
  - **Combat repositioning slow-walked.** It now runs. Slow-walking to cover under
    fire keeps a bot in the open longer and reads as indecision. `_reposition`
    takes `haste`/`pose` options, so the v3 support roles keep the gentle walk
    they were tuned with.
- **Saws and other devices without a TimerGui were invisible** (user-reported:
  the inner vault cage saw). Device state lives on *two* extensions —
  `unit:timer_gui()` (the screen and timer) and `unit:base()` (the `Drill`
  extension, which carries its own `_jammed`/`_powered` plus the
  `is_drill`/`is_saw`/`is_hacking_device` flags). v4 read only the timer gui and
  returned nil without one, so a saw was never even a candidate. Both are now
  read and merged pessimistically — if either says jammed or unpowered, the
  device needs a bot — and the fallback scan recognises a device by the base
  flags as well as by a timer gui.
- **Discovery now catches a device the moment it stops.** PostHooks on
  `Drill:set_jammed` and `Drill:set_powered` mean any drill, saw or hacking
  device registers itself as it breaks, rather than waiting to be swept up. That
  covers the cases the `TimerGui:update` hook cannot see at all: a saw with no
  timer gui, or a device whose extension update is disabled.
- **The drill restart was incomplete, and would have desynced clients.** It called
  `set_jammed(false)` alone, which leaves a power-cut drill exactly as dead as it
  found it. It now calls `TimerGui:start()`, which the decompiled source shows is
  idempotent (guarded by `if not self._started`, so a running drill keeps its
  progress) and which restores power *and* clears the jam in one call. Crucially,
  `set_jammed` broadcasts itself but **`set_powered` broadcasts nothing** — vanilla
  syncs it separately via `set_mission_door_device_powered`, and so do we now.
  Without that the host would see a running drill and every client a dead one.

### Changed
- **Every setting is now reachable from the options menu.** Thirteen had
  accumulated with no menu entry across v1–v5 — including *all eleven* v5 layers,
  so the entire hybrid brain was console-only and a player had no way to try it,
  or to switch a layer off if it misbehaved. `min_bag_value` had been
  unreachable since v1. The v5 layers are grouped by what a player is most likely
  to touch: the two that change how bots act (human-like behaviour with its
  intensity slider, and crew splitting), then the execution systems, then the
  read-only sensing layers.
- `tests/test_menu_coverage.lua` enforces this from now on rather than relying on
  anyone remembering. Adding a key to `ALB.DEFAULTS` fails the suite until it is
  either wired into the menu — with a callback and localised strings — or listed
  as deliberately hidden *with a written reason*. It also catches menu items bound
  to settings that no longer exist, sliders bound to booleans, missing
  localisation, and malformed `options.json` or `english.txt` (either of which
  costs the whole page silently).
- `sensors.can_take_new_job` now also excludes a bot holding a blackboard claim.
  The interaction driver claims a target on assignment and issues the move
  objective on the *next* tick; in that window the loot scheduler would otherwise
  see a bot with no task objective and hand it a bag, leaving it reserved for a
  drill and carrying loot at once with one of the two jobs silently abandoned.
- The goal arbiter counts the interaction driver's discoverable targets alongside
  the coordinator's candidates. Counting only the coordinator's would allocate
  zero bots to non-loot work the moment a definition migrated off the task
  registry — silently undoing V5.3's arbitration with nothing to show for it.
- The behaviour manager routes its choice through the gate: it skips
  re-selection entirely on scans when a bot is not due, holds a new intention for
  the reaction window, declines to switch on a hair, and loosens repositioning
  destinations. A deliberating bot keeps its previous objective rather than being
  released — cutting it loose would have it stand still for the reaction window,
  which is worse than either option. A jittered destination that misses the
  navmesh retries the exact position, so humanisation cannot silently stop bots
  repositioning.
- `behavior.select` now also returns the runner-up's raw utility (a second return
  value; existing callers are unaffected). Reported at face value rather than
  through hysteresis, because "were these genuinely close?" is a question about
  the options, not about which one happens to be running.
- `task_scheduler`, the greedy `scheduler` fallback and `coordinator` now source
  their bot pool from the arbiter when it is arbitrating — one line each, and
  nothing else in those files changes. `pool_for` returns nil (not an empty
  table) when arbitration is off, so each call falls straight through to
  `bots.available()`. Two INVARIANT tests in `tests/test_arbiter.lua` run the
  real coordinator over one fixture with no arbiter present and with a disabled
  arbiter loaded and assert the assignments are identical — and then assert that
  *enabling* it does change them, so the first test cannot pass vacuously.
- The headless mock gained `mock.opaque_key()` — a stand-in for `unit:key()`
  that, like the userdata the engine actually returns, is usable as a table key
  and **fatal to compare with `<`**. A plain string cannot reproduce that
  failure, which is how a `table.sort` over raw keys shipped once before: the
  sort raised, the registry's pcall swallowed it, and the manager silently did
  nothing every scan while filling the log. `tests/test_engine_key_safety.lua`
  now drives the arbiter, intent prediction, the influence map, teamwork and the
  blackboard with keys that reject comparison. Reintroducing the original bug
  fails six tests.
- The "no placeholders" and "logging never influences control flow" source scans
  now derive their file list from `init.lua` instead of a hand-maintained copy.
  A duplicated list stops covering new code the moment someone adds a file and
  forgets to add it twice — which is exactly when something would slip through.
- The behaviour manager and the mission coordinator now build their per-scan
  context from the world model's snapshot, and pass it through as `ctx.world`.
  Both keep their v4 gathering as an exact fallback for when the world model is
  switched off or has not ticked yet, so neither depends on it.
  `tests/test_behavior_ctx.lua` holds the two paths to the same answer.

## 4.1.0-dev — Structured diagnostics (in progress)

A structured debugging and logging layer covering every subsystem. Purely
observational: no gameplay behaviour changes, and the 184 tests that predate this
work still pass unmodified.

### Added
- **Structured logging core** (`lua/logging/core.lua`). Every record carries
  timestamp, frame, tick, subsystem, severity, bot, AI state, task id, bag id,
  mission state and message. `TRACE` added *above* `DEBUG` so saved `log_level`
  values keep their meaning.
- **Subsystem filtering** — 25 subsystem ids, selectable via `log_subsystems`.
- **Four sinks**: the SuperBLT console, a bounded in-memory flight recorder (on by
  default, no disk access), a rotating text log, and a JSON Lines log.
- **Ambient context** (`logging/context.lua`) — mod-side frame and tick counters,
  live mission state, and bot/AI-state resolution, all resolved once per scan.
- **Stable identifiers** — loot jobs and coordinator task instances now carry
  monotonic ids, so a unit of work can be followed from assignment to completion.
- **Automatic instrumentation** (`logging/tap.lua`) of the event bus, manager
  registry and task registry — new managers, events and task types are covered the
  moment they exist.
- **Metrics** (`logging/metrics.lua`) — counters, bounded timing series with
  p50/p95/max, cache hit rates and heap snapshots. Feeds performance-spike warnings.
- **Watchdog** (`logging/watchdog.lua`) — warns once per occurrence on duplicate
  reservations, duplicate jobs, invalid job phases, blackboard claim leaks,
  deadlocked jobs, excessive retries and performance spikes.
- **Debug commands** (`ALB.dbg.*`) — runtime dumps of scheduler state, reservation
  table, active jobs, bot status, mission analysis, navigation, performance,
  outstanding warnings and the flight recorder. Console + menu buttons. They work
  even at `log_level` OFF, which is when a bug report is usually captured.
- **Diagnostics menu section** with 11 settings and 11 dump buttons.
- **`docs/LOGGING.md`** — field reference, subsystem list, settings, commands,
  cost model and stated limitations.

### Changed
- `lua/log.lua` is now a compatibility facade over the structured core. The five
  legacy methods and the numeric constants are unchanged, and legacy call sites
  still produce byte-identical console output.
- All 47 pre-existing log call sites converted to the lazy `fmt, ...` form, so a
  suppressed line no longer builds its string.
- Failures in `util.try`, the event bus and the manager registry were reported at
  DEBUG, where nobody saw them; they are now WARN with full context.
- The mode gate now names *why* the mod is idle, once per reason rather than per
  frame — the most common support question.
- State invariants extracted to `logging/invariants.lua`, shared by the in-game
  self-test and the watchdog so the two cannot disagree.
- Loot-filter rejections are counted by reason and summarised rather than logged
  per bag.

### Performance
- Disabled logging costs one field read, one table index and a boolean test.
  Messages are formatted only past the gate; `tests/test_log_overhead.lua` asserts
  no measurable heap growth over 20,000 suppressed calls.
- At `log_level` OFF the taps unwrap entirely, the watchdog is skipped by the
  registry, and every sink but the console detaches.
- A default install opens no files.

### Safety
- `tests/test_log_overhead.lua` reads the source of every gameplay module and
  fails if a log call appears in an assignment, a `return`, or a condition —
  instrumentation is structurally unable to influence control flow.
- Sinks are isolated; one that fails three times is detached for the session.

## 4.0.0-dev — Autonomous teammate (in progress)

Evolving the v3 logistics brain into a general co-op teammate. Every v1/v2/v3
system is preserved; v4 is strictly additive and inert until its modules are
enabled. Delivered so far (offline suite green at each step):

### Added
- **Coordinator spine** — a shared coordination *blackboard* (facts + generalised
  claims), a runtime *capability-probe* layer (modules self-disable where the game
  API is absent), a host-only *sync* wrapper (one guarded choke point for
  `send_to_peers_synched`), a generalised *task-type registry*, and the *mission
  coordinator* that assigns the optimal bot × task matching with the existing
  Hungarian solver. Inert until task types register, so the v3 loot flow is
  unchanged.
- **Task-instance lifecycle** — `start` (claim + run + track) and `reconcile`
  (end/release finished, completed, invalid or timed-out tasks); the reusable
  engine every game-interacting task type builds on.
- **Threat assessment** — a live danger map (special-unit weighting, spatial
  point-danger, combat-intensity level, safest-cover queries) published to the
  blackboard. Read-only, feature-detected, fails safe.
- **Combat assistance** — threat-aware *take cover* and *regroup* for idle bots,
  built on the v3 behaviour layer: idle bots only, gentle reposition only,
  outranked by loot/revive, silent unless a fight is hot — never overrides vanilla
  combat. On by default (assist-tuned).
- **Drill management** (experimental, off by default) — the first coordinator task
  type: a free bot walks to a jammed drill/saw and restarts it (`set_jammed(false)`,
  which the engine auto-syncs), paying the same travel time a player would.
  Feature-detected (self-disables without the drill API), discovered via a TimerGui
  hook (no map hardcoding), and integrated so a drill-tasked bot leaves the loot pool.
- **ECM management** (experimental, off by default) — in stealth, a free bot places
  and chains ECM jammers to keep coverage continuous without wasteful overlap (the
  chaining policy is a pure, unit-tested core). Spawns a real deployable owned by the
  host peer, host-only + feature-detected; the riskiest surface, so opt-in only.
- **Menu + config** — in-game toggles for the new assists (Threat Assessment,
  Combat: Take Cover, Combat: Regroup, Drill Management, ECM Management) with
  localization.

### Notes
- Default posture is *assist-tuned*: vanilla-equivalent and light tactical assists
  on by default; balance-shifting and experimental modules stay off and gated.

## 3.0.0 — Autonomous logistics brain

A modular, event-driven evolution of the v2 loot AI. Every v1/v2 primitive is
preserved; v3 builds on top.

### Added
- **Modular manager architecture** — an event bus, a manager base + registry, and
  independent managers (mission analysis, navigation, reservation, task
  scheduling, delivery, behaviour, stats), with a clean extension point.
- **Vanilla event hooks** — alarm, loot secured and objective transitions feed the
  event bus, so the system reacts to change instead of polling. Defensive,
  feature-detected, installed once per session.
- **Mission analysis** — drop-off classification (loot zone / zipline / vehicle:
  van|boat|heli|…), escape-state tracking, `destinations_changed` / `escape_changed`
  events, and TTL caching that skips re-enumeration for static drop-off sets.
- **Predictive, globally-optimal planner** — a Hungarian minimum-cost assignment
  over the bot × bag cost matrix (value, efficiency, distance, mission, escape,
  danger, congestion), with ETA-based deferral for workload redistribution. Falls
  back to the v2 greedy scheduler for very large problems or when disabled.
- **Navigation manager** — per-bot stuck detection + rate-limited recovery (only
  ever re-issues our own objectives), advisory path smoothing, route selection and
  moving-target helpers.
- **Cooperative logistics** — moving-target delivery refresh (driving escapes),
  event-driven redistribution to a better drop-off, and opt-in forward staging
  that breaks long hauls into cooperative hops.
- **Utility-AI behaviours** — assist combat, escort player and clear path for idle
  bots, chosen by utility with hysteresis. Off by default; only act when a bot is
  idle; never override vanilla combat.
- **Presets** — Balanced / Aggressive Looter / Cautious / Stealth Priority / Max
  Performance one-click tuning.
- **Statistics, self-test and hot-reload** — a session stats report, an in-game
  invariant self-test, and live reloading of the settings file, all from the menu.
- **Headless test harness** — an offline unit suite for the pure logic, runnable
  under bundled LuaJIT 2.1 (`python tests/run.py`) or native `luajit`.

### Changed
- The controller now runs a heist lifecycle + event pump + manager iteration
  around the existing throttled scan; the discover, schedule and carrier-resume
  phases delegate to the new managers, each with a fallback to the v2 path.

## 2.0.0 — Smarter coordination
- Centralized scoring scheduler, adaptive multi-bot coordination, opt-in loot
  relay, route-aware cached pathfinding, broader dynamic discovery, priority
  suspension, and diagnostics (profiler + debug overlay).

## 1.0.0 — Initial release
- Host-authoritative AI loot carrying in Stealth and Loud, built entirely on
  vanilla objectives, navigation, carry and loot systems.
