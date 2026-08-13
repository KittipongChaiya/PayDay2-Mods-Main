# Crew Combat Brain — Design Spec

**Date:** 2026-08-13
**Project:** Auto Loot Bots (PayDay 2 BLT mod, Lua)
**Baseline:** branch `5.7` @ `2c2af5f` (v5.7.0-dev)
**Status:** Approved design, pending implementation plan

## Context

The 5.7 baseline decoupled combat behind a capability-based provider API
(`lua/providers/`, `docs/COMBAT-API.md`) intended for external combat-AI mods.
No such mod exists. The intel layer (`api.enemies()`, `advantage_at`,
`tension_at`, `line_of_sight`, predicted danger) was built purely for that
absent consumer. This project fills the hole with a first-party combat brain
that makes the team bots more powerful.

Development on this line is playtest-driven only: fixes come from observed
in-game behavior and `[ALB]` logs, never from source audits or reflection
passes. The `mods/Auto-Loot-Bots-7.0.0` branch is read-only history; nothing
is cherry-picked from it.

## Goals

Ranked by user priority:

1. **Smarter tactics** — target prioritization, focus fire, firing positions
   chosen from the intel layer, later flanking and suppression.
2. **Stronger stats** — damage, accuracy, and reaction-delay multipliers.
3. **Special actions** — grenade throws, domination/cuffing, aggressive
   revives.

Balance philosophy: everything tunable from the mod menu, with strong defaults
tuned for **Death Sentence / One Down**. Power should be noticeable but
configurable, not hardcoded overkill.

## Non-Goals

- Replacing vanilla team-AI combat logic wholesale (rejected as Approach 2:
  too invasive, breaks other mods, fights the engine).
- Retiring the provider API. External combat-AI mods must still be able to
  take over.
- Any client-side behavior. Team AI is host-controlled; the brain is
  host-only.

## Architecture

The Crew Combat Brain becomes the **built-in default provider** in the
registry's per-capability ownership lookup (`lua/providers/registry.lua`).
Today, unclaimed capabilities fall through to minimal survival; after this
change they fall to the Crew Brain when it is enabled in the menu.

Key properties:

- **In-process and trusted** — no heartbeat needed for the built-in brain.
- **Yields per-capability** — any healthy registered external provider that
  claims a capability takes it from the brain; the existing lifecycle/health
  machinery returns it on provider failure. The registry's ownership answer is
  the single source of truth; the brain never steers a bot whose relevant
  capability an external provider owns.
- **Survival is untouched** — `lua/survival/behaviors.lua` (`hold_cover`,
  `regroup`) keeps running underneath, exactly as it does under an external
  provider that claims only `engage`.
- **The existing bridge does logistics** — the brain owning `engage` activates
  `lua/providers/bridge.lua`: bot enters a fight → logistics suspended with a
  resume point; fight ends → bag, reservation, and interaction clock restored.
  No new suspension code is written.
  *Phase 1 amendment:* the bridge deliberately stands down for the built-in
  provider (`BUILTIN_ID`), so no logistics pause happens in Phase 1 — the
  brain's `engage` claim is a reservation, not an implementation. Suspension
  remains a consequence of external delegation only; the bridge activation
  described above is deferred to the engagement policy of a later phase.

The brain implements (over its phases): `engage`, `target_selection`,
`advanced_positioning`, later `flanking`, `suppression`, `combat_planning`.

## Components

New directory `lua/combat_ai/`:

| Module | Job | Phase |
|---|---|---|
| `brain.lua` | Provider descriptor + per-bot combat tick; decides when a bot fights vs loots via the existing bridge/danger policy | 1 |
| `targeting.lua` | Enemy threat scoring and crew focus fire. Pure scoring functions; a small hook re-ranks vanilla team-AI target selection | 1 |
| `positioning.lua` | Elects firing positions from the intel layer; moves bots via ALB's objective machinery (`lua/managers/behavior.lua`) | 1 |
| `stats.lua` | Tweak-data multipliers (damage, accuracy, reaction delay) read from settings, applied at heist load, clamped | 2 |
| `maneuvers.lua` | Flanking routes and suppression posts | 3 |
| `actions.lua` | Grenades, domination/cuffing, aggressive revives — each behind its own toggle | 3 |

Threat scoring order: special type (cloaker, taser, medic, sniper) >
damage output > proximity > isolation.

## Data Flow (per brain tick)

Piggybacks on ALB's existing scan cadence; no new update loop.

1. Read the enemy snapshot and danger fields the intel layer already builds.
   The brain consumes the same public API surface an external mod would
   (`AutoLootBots.api`), keeping the API honest.
2. `targeting.lua` scores enemies and elects one **crew focus target**; a
   hook nudges each bot's vanilla target choice toward it.
3. `positioning.lua` picks each fighting bot a firing position — sightline to
   the focus target, positive `advantage_at`, outside predicted danger — and
   issues a repositioning objective.
4. The bridge suspends/resumes logistics around the fight as it already does
   for external providers.

## Configuration

Follows the existing `menu.lua`/config pattern:

- Master toggle for the Crew Combat Brain.
- Per-feature toggles (focus fire, positioning, flanking, suppression, each
  special action).
- Sliders: damage multiplier, accuracy, aggression.
- Defaults tuned against Death Sentence / One Down.
- Saved-settings keys validated on load; invalid values fall back to defaults.

## Error Handling

- Every engine-facing hook is `pcall`-guarded (house style). A throwing brain
  module disables that module for the rest of the heist and logs it; bots
  degrade to vanilla combat + survival, never to broken.
- Stats multipliers clamp to hard ranges (e.g. damage ×0.5–×4) regardless of
  configuration.
- Host-only gating uses the same checks ALB already uses.

## Testing

- Harness: `python tests/run.py` (1147 tests green at baseline; must stay
  green).
- Scoring and position election are pure functions — direct unit tests.
- New suites: `test_targeting.lua`, `test_combat_positioning.lua`,
  `test_brain.lua` (ownership yielding: external claims `target_selection` →
  brain targeting goes quiet; revoke → it returns), stats clamping tests.
- In-game validation is playtest-driven: run a Death Sentence heist, read the
  `[ALB]` log, fix what misbehaved.

## Phases

Each phase is shippable and playtestable on its own.

1. **Core tactics** — `brain.lua`, `targeting.lua`, `positioning.lua`;
   registered as the built-in default provider. Bots focus-fire specials from
   good positions.
2. **Stats** — `stats.lua` + menu sliders, Death Sentence defaults.
3. **Advanced** — `maneuvers.lua` (flanking, suppression) and `actions.lua`
   (grenades, domination, aggressive revives).

## Decisions Log

| Decision | Choice |
|---|---|
| Power type | Tactics + stats + special actions, in that priority order |
| Balance | Menu-tunable, strong defaults, tuned for DS/One Down |
| External providers | Still take over; brain yields per-capability |
| Approach | Layered brain: objectives + surgical hooks + tweak-data (not a vanilla-logic replacement) |
| Known 5.7 field bugs | Left as-is; fixed only when they reappear in playtesting |
