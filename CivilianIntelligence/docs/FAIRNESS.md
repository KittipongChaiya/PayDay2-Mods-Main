# Fairness

An AI mod can improve behaviour by cheating — giving the AI information it should not
have, or reaction times no person could manage — and the result feels wrong without
being obviously wrong. This document states exactly what Civilian Intelligence will
not do, and where each guarantee is enforced.

Every invariant below has a named test. None of them is a matter of care or
convention.

---

## I1 — Never an earlier alarm

Reporting hesitation can only ever add time. Every write to
`data.call_police_delay_t` compares against the existing value and only ever raises
it, and vanilla's own `math.max` against its random draw keeps its own floor.

*Enforced:* `mind/decide.lua` clamps hesitation into `[0, 1]` before scaling by a
non-negative cap, so a negative delay is unrepresentable.
*Tested:* `test_decide` — "no combination of inputs can ever produce a negative
delay" (400 random personalities × 18 states); `test_actuator` — "reporting can only
ever be pushed later".

## I2 — Never an earlier escalation

The same, for the idle→flee transition.

*Tested:* the same decide test covers both levers; `test_actuator` — "a reschedule
never moves a callback earlier".

## I3 — No information a civilian could not perceive

Belief may enter from exactly four places:

1. **An alert vanilla's listener delivered.** The engine has already applied radius,
   the civilian's access filter, and an obstruction check. Alerts the civilian
   *itself* caused are rejected: vanilla routes a civilian's own state changes back
   through `on_alert`, and `_upd_detection` synthesises `{"vo_cbt", data.m_pos}`
   against the same civilian every detection pass (`civilianlogicidle.lua:397`).
2. **A detection vanilla marked `identified` AND `verified`.** Verified means the
   detection pass confirmed line of sight with a ray. An *unverified* detection is a
   suspicion the engine has not confirmed, and acting on one would be a civilian
   reacting to somebody they have not seen.
3. **Three global facts**: is the alarm raised, are weapons hot, is the heist still
   quiet. None is positional; knowing an alarm is going off is not knowing where
   anyone is.

There is no scanning for players, no rays of the mod's own, no reading anyone's
position.

**Remembered positions are copied, not referenced.** Every position the engine hands
out is a live vector it mutates in place — `data.m_pos` is
`unit:movement():m_pos()` (`copbrain.lua:424`), attention positions come from
`handler:get_ground_m_pos()` (`coplogicbase.lua:776`). Holding the reference meant a
remembered sighting silently tracked the criminal around the map forever, through
walls. This was a real defect in 1.0.0, found by audit rather than by test.

**Remembered positions expire.** A threat position is used for eight seconds
(`controller.THREAT_FRESH_S`). Past that a civilian knows somebody dangerous is
around but not where — which is what a person would actually know. Steering them away
from a position the threat left long ago would be a wallhack wearing a memory
costume.

*Tested:* `test_boundary` forbids `all_criminals`, `all_player_criminals`,
`all_AI_criminals`, `criminal_record`, `raycast` and `get_criminals` anywhere in the
mod; `test_percept` — "an UNVERIFIED detection is not knowledge" and "a percept
carries a COPY of the position"; `test_vanilla_sequences` — "a remembered position is
a snapshot, not a live tracker".

## I4 — No new alerts, netmessages or objectives

Alerts drive guards and police. Netmessages break host/client sync. An objective
would override mission scripting.

*Tested:* `test_boundary` forbids `propagate_alert`, `send_to_peers`, `send_to_host`,
`LuaNetworking`, `set_objective`, `on_police_called` and `call_the_police` across
every module.

## I5 — Host authoritative

Civilian brains only run on the host, but the gate is explicit rather than assumed.

*Tested:* `test_controller` — "a client does no work at all".

## I6 — Bounded compliance

`compliance_mul` scales the submission one shout confers. Vanilla's single shout maxes
the meter, so a multiplier of `1/N` means N shouts — and the value is clamped at
`1/max_shouts_to_comply`. However defiant a civilian is, the configured number of
shouts always works. This is a guarantee, not a tendency.

A shout can also never *undo* earlier compliance: the actuator never writes a meter
value below the one it captured.

*Tested:* `test_decide` — "however defiant, the configured number of shouts always
works" (4 caps × 300 personalities × 9 states); `test_actuator` — "compliance never
drives the meter below where it started"; `test_vanilla_sequences` — "the promised
number of shouts actually makes a civilian comply", which replays vanilla's clipping
line and was the test that caught this being unachievable in 1.0.0.

## I7 — Determinism

`math.random` is never called. PAYDAY 2 shares one global Lua generator that the game
itself draws from; taking numbers out of it would shift vanilla's own sequence, so the
mod would perturb behaviour it never touched. It would also make a run
irreproducible, which makes a bug report unusable.

The mod owns a generator seeded per heist from the level id. The same heist gives the
same civilians the same personalities.

*Tested:* `test_boundary` — "nothing anywhere in the mod uses the shared random
generator" and "nothing seeds the shared generator either", scanned across every
module.

## I8 — Exact vanilla when off

`enabled = false`, a client, a mission-owned civilian, an unrecognised game build, a
civilian with no memory, or an exhausted frame budget all produce the *identity
intent* — every delta zero, every multiplier one — and the actuator writes nothing.

*Tested:* `test_controller` — five separate stand-down tests, each asserting both no
memory formed and an identity intent.

---

## The balance drift, stated plainly

I1 and I2 forbid acting sooner than vanilla. Hesitation therefore only ever pushes
reports **later**, which is a small drift in the player's favour during stealth.

Three things bound it:

- It applies only **below the certainty threshold**. A civilian who has clearly seen
  what is happening reports on vanilla's own schedule — the mod adds nothing.
- It is **capped** by `report_delay_max_s` (4 s by default, 15 s maximum).
- The **`vanilla_plus` profile** sets it to 1 s, for players who want the variance
  without the drift. Setting it to 0 disables the lever entirely.

This is a deliberate, bounded, configurable deviation. It is not a claim of
neutrality, and the mod does not pretend otherwise.

The other levers are neutral by construction: lever 4's spread is symmetric (verified
to average zero across 3000 personalities), lever 3 changes direction rather than
timing, and lever 5 is symmetric about vanilla with a hard floor.

---

## Verifying it yourself

The headless suite proves these against every input it can imagine:

```bash
python tests/run.py
```

**A caveat worth stating, because it has already been true once.** A green suite
proves the mod is consistent with the engine as the tests *model* it. Version 1.0.0
passed 308/308 while four of its five levers were broken, because its stand-ins
encoded the mod's own assumptions. `tests/test_vanilla_sequences.lua` now replays
sequences taken from the decompiled source with line citations; a claim about vanilla
that is not reproduced there is not verified, only believed.

The suite also cannot prove anything against a settings file you edited by hand, a
profile another mod applied, or a game build whose reaction constants differ. That is what the
in-game check is for:

```lua
CivilianIntelligence.selftest()
```

It re-derives the full decision matrix against your *live* settings and reports any
violation by invariant number. It is deliberately capable of failing — a test in
`test_load_smoke` feeds it a deliberately unfair decision and asserts that it
complains.
