# Architecture — module boundaries

Auto Loot Bots is a **loot-logistics brain**. As of 5.7 it does not make combat
decisions, and the file tree says so: there is no `lua/combat/` directory.

This document describes what each part owns, which is the same thing as describing
what it is not allowed to do.

---

## 1. The ownership model

| Auto Loot Bots owns — always | An external combat AI owns — when present |
|---|---|
| Logistics planning | Offensive combat decisions |
| Objective execution | Target selection |
| Interaction FSM (drills, ECM, …) | Tactical engagement |
| Reservation | Advanced positioning |
| Recovery | Combat planning |
| **Survival safety** | — |

Neither side reaches into the other's column.

**Survival safety is not a combat capability.** Moving a bot out of a dangerous
spot, and bringing an isolated bot back to the crew, are what a logistics mod needs
in order to finish a haul. They are never revoked wholesale — only per capability,
and only when a provider explicitly claims that capability (§4).

---

## 2. The three categories

Every behaviour in the mod belongs to exactly one.

**(1) Logistics / objective.** Finding bags, scoring assignments, pathing,
carrying, delivering, staging, relaying, repairing drills, placing ECMs,
reservations, recovery, humanisation. Permanent. Nothing external can take these.

**(2) Self-preservation.** Getting out of the open (`hold_cover`), rejoining the
crew (`regroup`), avoiding unsafe routes, dropping a haul when badly hurt, not
starting work in a hot spot. Required for (1) to function at all. Kept unless a
provider claims the specific capability.

**(3) Combat decision making.** Target selection, engagement, suppression,
flanking, tactical positioning, combat planning. **Auto Loot Bots does none of
this.** Two behaviours from before 5.7 (`assist_combat`, `escort_player`) are in
this category and survive only as deprecated built-in capabilities — see
`docs/MIGRATION-v5.7.md`.

---

## 3. Package map

```
lua/
  survival/           CATEGORY 2 ONLY. Nothing here can name an enemy.
    safety.lua          pure: retreat_point, crew_centre, isolation
    behaviors.lua       hold_cover + regroup descriptors

  providers/          The delegation architecture. ALB owns none of these decisions.
    contract.lua        capability vocabulary (CLOSED), validation, events, versions
    lifecycle.lua       pure 7-state provider FSM
    registry.lua        registration, capability ownership map, ALB.combat_ai
    health.lua          heartbeat, strikes, violations, per-capability health
    detect.lua          registration / probe / curated database
    detect_db.lua       known AI mods (data only, can never disable survival)
    bridge.lua          suspend -> delegate -> resume
    deprecated.lua      DEPRECATED assist_combat + escort_player

  api/                The ONLY supported surface for another mod.
    state.lua           read-only exports
    control.lua         interruption requests

  intel/
    danger.lua          THE danger authority — one definition of "dangerous"
    influence.lua       temporal + predictive danger field
    visibility.lua      budgeted line of sight
    intent.lua          per-player goal inference

  nav/placement.lua     spacing + the navmesh snap rule (pure)
  core/suspension.lua   suspension tokens + resume points

  combat.lua            DEPRECATED shim for the old ALB.combat global
```

Everything else — `jobs`, `scheduler`, `deposit`, `relay`, `destinations`,
`managers/*`, `logistics/*`, `planning/*`, `human/*`, `perception/*`, `logging/*` —
is category 1 and unchanged in shape by this work.

---

## 4. Capability ownership

Ownership is **per capability**, computed every scan as a lookup with the built-in
provider as the default value — not as a list of overrides. A capability nobody
claims cannot fall through a gap, because there is no gap.

| Capability | ALB serves it? | What claiming it replaces |
|---|---|---|
| `engage` | never | nothing of ALB's |
| `target_selection` | never | nothing of ALB's |
| `suppression` | never | nothing of ALB's |
| `flanking` | never | nothing of ALB's |
| `advanced_positioning` | never | nothing of ALB's |
| `combat_planning` | never | nothing of ALB's |
| `retreat` | yes | `hold_cover` only |
| `regroup` | yes | `regroup` only |
| `assist` (deprecated) | yes | `assist_combat` only |
| `escort` (deprecated) | yes | `escort_player` only |

A provider declaring `{"engage", "target_selection"}` says *"I decide how to
fight"*. It has not said *"stop keeping your bots alive"*, and Auto Loot Bots keeps
retreating and regrouping exactly as before. This is the single property most
easily lost in a refactor, so `tests/test_combat_invariant.lua` asserts it directly.

A withdrawn behaviour is removed from the utility contest entirely, not merely
outranked. Outranked would still run whenever the other mod happened not to act,
which is how two systems end up steering one bot several times a second.

---

## 5. Tick order

Registration order in `init.lua` **is** tick order.

```
mission_analysis → threat → world_model → influence → visibility → intent
  → combat_ai        (resolve capability ownership + provider lifecycle)
  → mission_plan → arbiter → teamwork
  → combat_bridge    (suspend / delegate / resume — after ownership, before the schedulers)
  → navigation → reservation → task_scheduler → coordinator
  → interaction → drills → ecm → behavior → delivery → stats → recovery → watchdog
```

`intel/danger.lua`, `nav/placement.lua`, `survival/safety.lua`, `core/suspension.lua`
and `api/*` are **libraries**, not managers: they hold no per-scan state and answer
live, so they have no position in this order.

---

## 6. Suspension

When a combat AI takes a bot, Auto Loot Bots stops driving it and **keeps
everything**: the bag stays linked, the job stays live, the reservation stays held,
the interaction instance is frozen with its claim intact and its timeouts stopped.

Five enforcement points, each one line:

| Point | While suspended |
|---|---|
| `sensors.can_take_new_job` | bot is not available for new loot work |
| `sensors.can_resume` | a carrier is not re-driven |
| `controller.resume_carriers` | skipped before delivery/relay adjustment |
| `managers/behavior.tick` | not driven; our reposition objective released |
| `managers/interaction.tick` | instance frozen (timestamps slid, FSM untouched) |

Suspension is **reference counted** and every token records which provider asked,
which is what makes revocation surgical: a provider that stops answering loses
exactly its own holds.

**Suspension is provider-driven only.** With no provider registered there is nobody
to call `request()`, so nothing ever suspends and a stock install behaves exactly as
5.6 did.

---

## 7. Enforcement

The boundaries above are checked against the shipped source by
`tests/test_contract_boundary.lua`:

1. only `intel/` and `managers/threat.lua` may name the danger maps — everything
   else asks `ALB.danger`;
2. nothing under `survival/` may name, enumerate or score an enemy;
3. only `providers/` may declare a combat capability;
4. `ALB.api` exposes exactly the documented functions, and reaches into no
   internals.

**An honest limitation.** Lua offers no sandbox. A provider *can* reach into
internals whatever these tests assert. What ships is a narrow documented surface, a
whitelist test over it, and runtime detection of the breaches Auto Loot Bots can
actually observe (a token held past `combat_hold_max`, callbacks that keep
throwing). This is enforcement by contract and detection, not by confinement, and
saying otherwise would be worse than the limitation.

---

## 8. Danger

One authority, `ALB.danger`, answering two genuinely different questions:

- `at(pos)` — **instantaneous**. What is here now. Used to decide whether a bot
  must move; that decision has to follow reality, not a memory of it.
- `sustained_at(pos)` — **with memory**. What has been here recently. Used to read
  a situation — a player who just walked out of a firefight is still fighting.

Before 5.7 five places each picked a map and wrote their own fallback chain, and
two of them could disagree about the same point in the same scan.

There is deliberately **no hysteresis** in the level: the influence map already owns
temporal smoothing, and a second one would be the duplication this module exists to
remove. The suspend/resume hysteresis is a policy about interrupting work and lives
in `providers/bridge.lua` with the rest of that policy.
