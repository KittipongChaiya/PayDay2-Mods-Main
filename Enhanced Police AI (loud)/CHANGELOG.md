# Changelog

All notable changes to Enhanced Police AI (Loud) are recorded here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [semantic versioning](https://semver.org/spec/v2.0.0.html).

## 1.0.0

First working version. An earlier build carrying this number was never released:
a forensic audit against the decompiled game source found it inert in play and
several of its advertised features impossible as designed. What follows is what
the mod actually does, with the vanilla branch behind each claim.

### Features

- **Assault-only activation.** Runs during the `build` and `sustain` phases of an
  active assault and is completely dormant everywhere else — stealth,
  anticipation, fade, control, regroup and negotiation. Clients run nothing.
- **Squad coordination.** Every squad is given one job per AI cycle: fix,
  assault, breach, hold or withdraw. A squad is never sent forward unless another
  is holding the crew in contact.
- **Commit timing.** A squad the coordinator has chosen to close is back-dated
  past vanilla's own `> 15` push threshold (`groupaistatebesiege.lua:3116`), so it
  moves when the force is ready rather than on an independent timer. The value is
  only ever moved backwards. Squads left fixing keep vanilla's own timing.
- **Suppression.** The grenade window is opened to coincide with an entry, and
  re-armed at the low end of vanilla's own cooldown range — never under it. The
  floor is read from `tweak_data`, so a modded cooldown is respected.
- **Breaching.** An attack that has stalled designates a charge-capable squad to
  force the entry.
- **Tactical withdrawal.** A squad below its strength threshold retires through
  vanilla's own `_assign_group_to_retire`, unless it is one of the last standing.
- **Threat evaluation.** Crew are scored on isolation, exposure, objective
  contest and how much police force is already engaging them (`engaged_force`,
  maintained by the engine at `groupaistatebase.lua:1222`). Used to decide which
  squad fixes and which closes; never written back to the game.
- **Presets** — `tactical` (default), `relentless`, `restrained` — plus
  per-subsystem toggles and a master switch.
- Performance budget with a three-step ladder, a fault fuse, debug logging, an
  in-game `EnhancedPoliceAI.selftest()`, and a headless test suite.

### Deliberately not features

Removed during the audit because the source showed they could not work as
designed. None of them were replaced with an approximation:

- **Flanking is not a job the mod hands out.** Vanilla's flank search
  (`:3171`) is gated on `not push`, and runs only for a squad taking the approach
  branch — so any squad the mod pushes has, by construction, given up its flank.
  The old design forced a push by removing `ranged_fire`, which meant it was
  destroying the flank on exactly the squads it meant to send wide. What the mod
  guarantees now is that it never removes a flank vanilla was going to make.
- **Target priority is internal only.** The field that would express it,
  `task_data.target_areas[1]`, is also fed to `_find_spawn_group_near_area`
  (`:666`), so writing it would move where reinforcements spawn.
- **No adaptation.** Its only outcome signal was `objective.moving_out`, which
  `:2952` sets for any objective carrying an area — always true, so it saturated
  in two cycles. `aggression` already expresses this under user control.
- **No commit-window synchronisation.** With flanking no longer an issued order
  there is no second manoeuvre to synchronise, and nothing consumed the setting.

### Guarantees

- No base game file is modified. **Five** SuperBLT hooks, all `PreHook`/
  `PostHook`, chaining rather than replacing, each feature-detected. No
  per-frame hook: all work rides the AI director's own ~2 s task (`:76`).
- No writes to `tweak_data`, no spawn API calls, and `target_areas` is off the
  write whitelist — so spawn counts and composition, force pool, assault phase
  durations, difficulty scaling, health, damage, armour and accuracy are exactly
  vanilla.
- Tactic edits are made on a private copy and restored at the start of every
  cycle, so nothing accumulates across an assault.
- No custom netmessage, no save data, no polling. One global.
