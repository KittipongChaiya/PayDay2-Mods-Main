# The engine seams

Three functions. That is the whole patch surface, and each one has a job that
could not be done any other way.

---

## S1 — `TeamAILogicIdle._get_priority_attention`

*Source: `lib/units/player_team/logics/teamailogicidle.lua:985`*
*Adapter: `lua/tactics/priority.lua`*

The most valuable seam in the game for this mod, and the safest one.

It is the single point at which a bot decides what to shoot, and it is called
from all four team-AI logic states — idle (`:548`), assault (`:158`), travel
(`:190`) and disabled (`:88`).

**It is used by nothing else.** The police run
`CopLogicIdle._get_priority_attention`, a different function on a different
table. Patching this touches bots and only bots — no guard required.

What the wrapper does: call vanilla, then, if the commander has named a target
this bot can legitimately engage, return that instead.

What it may never do, each with a test:

- return an attention object the engine did not offer *in this very call* — the
  engine would then hold a record it has no state for
- return an unidentified or non-hostile contact (civilians, hostages)
- raise the reaction value — the reaction returned is the engine's own for that
  contact
- invent a priority slot outside vanilla's 1–7 vocabulary

### The signature trap

Three call sites pass three arguments; `teamailogicdisabled.lua:88` passes
**four** (`data, objects, reaction_func, data.cool`). The wrapper forwards
varargs and returns exactly three values. Dropping the fourth argument would
silently change vanilla's behaviour for a downed bot.

### The slot vocabulary

Callers branch on `slot > 3` — it gates turning to intimidate civilians and
marking an objective as called. So a chosen target is given slot 2 when visible
and 6 when not, which are inside vanilla's own visible/not-visible bands. When
the mod agrees with vanilla's pick it returns vanilla's slot untouched.

---

## S2 — `TeamAILogicAssault._upd_enemy_detection`

*Source: `lib/units/player_team/logics/teamailogicassault.lua:145`*
*Adapter: `lua/tactics/cadence.lua`*

Team-AI exclusive.

Vanilla re-evaluates cover on a fixed two-second timer
(`TeamAILogicAssault._COVER_CHK_INTERVAL`), which is fine while a fight is static
and far too slow the moment it is not: a bot told to engage something new keeps
standing behind cover chosen for the previous target.

The adapter does one small thing — when the commander *changes* a bot's focus, it
brings the engine's own existing timer forward, once, and never closer than 0.5 s.
It does not add a check, a search or a path.

Positioning then follows targeting for free: `CopLogicAttack`'s cover search
picks cover relative to `data.attention_obj`, which S1 has already pointed at the
right enemy.

---

## S3 — `CopLogicAttack._chk_wants_to_take_cover`

*Source: `lib/units/enemies/cop/logics/coplogicattack.lua:1444`*
*Adapter: `lua/tactics/cover.lua`*

**The one seam this mod patches that the police also run.** `CopLogicAttack` is
shared by every combatant in the game.

The guard is logic-table identity: a bot's `data.logic` is one of the tables in
`TeamAIBrain._logics`. That is cheaper than a slot-mask test and, unlike one, it
is correct for converted enemies — a Joker is on the crew's side but runs cop
logic, so it must stay untouched.

The adapter is deliberately **one-directional**: it can talk a bot *into* cover
that vanilla would not have taken, and never out of cover that vanilla wanted.
Making a bot less safe than vanilla is a nerf dressed up as a tactic.

---

## Not patched, on purpose

| Function | Why not |
|---|---|
| `TeamAIBrain` (anything) | It is Auto Loot Bots' actuation channel. Hooking it would intercept that mod's own calls and make ownership unenforceable for both of us. |
| `TeamAILogicIdle.on_long_dis_interacted` | This is the player shouting at a bot. A direct instruction from a human always wins; the mod never argues with one. |
| `CopActionShoot` (anything) | Spread, falloff, aim delay, burst length. This is where a tactics mod becomes an aimbot. |
| `CopLogicAttack._update_cover` / `._find_flank_pos` | Rewriting cover *selection* needs the navigation manager and is the highest-risk change available. Redirecting `attention_obj` via S1 already makes cover selection follow the plan, for free and with no risk. |

## The mod issues no objectives at all

There was a `tactics/rescue.lua` that set a revive objective directly on a bot's
brain. It was removed, for two reasons.

It did not work. `CopLogicTravel.upd_advance` requires `objective.nav_seg or
objective.type == "follow"` (`coplogictravel.lua:268`); anything else falls to
`CopLogicBase._exit(data.unit, "idle")`. An objective with no `nav_seg` sent the
bot straight back to idle without moving, and with no `action` variant it could
not have performed the revive on arrival either.

More importantly it was unnecessary. `TeamAILogicDisabled._register_revive_SO`
(`teamailogicdisabled.lua:238`) publishes a revive special objective the instant a
bot goes down, and `PlayerBleedOut._register_revive_SO` (`playerbleedout.lua:276`)
does the same for a downed player. Both build a complete descriptor — `nav_seg`,
act variant, `action_duration` from `tweak_data.interaction`, a followup
objective, a `fail_clbk` and an `admin_clbk` — and register it through
`managers.groupai:state():add_special_objective`, which is what makes it
cancellable when the casualty is picked up by somebody else. A directly-set
objective is invisible to that path, so it could never be withdrawn.

What this mod contributes to a revive is cover fire: `analysis/threat_score.lua`
promotes whatever is standing over a casualty, so the special objective the
engine has already published can be taken safely.
