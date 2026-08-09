# Enhanced Team AI (loud)

Better tactical decisions for your PAYDAY 2 AI teammates — **in loud only**, and
provably nothing at all before the alarm.

Vanilla bots fight individually and rank targets mostly by distance. That is why
a bot will keep plinking at the patrolman in front of it while a Bulldozer walks
through the door, why three bots shoot three different cops instead of killing
one, and why nobody comes to pick you up.

This mod makes one plan for the whole crew and hands each bot its part of it.

---

## What it changes

| | |
|---|---|
| **Target choice** | Enemies are ranked by how fast they can hurt the crew, not by how close they are |
| **Focus fire** | The crew converges on one enemy instead of spreading fire across three |
| **Burst discipline** | A bot does not abandon a target mid-burst for a marginally better one — but a Bulldozer still interrupts immediately |
| **Specials** | Bulldozers, Cloakers, Tasers and snipers are dealt with ahead of ordinary police |
| **Incoming fire** | Whatever is shooting at the crew right now is answered first |
| **Protection** | Enemies standing next to a player, or over a downed teammate, are promoted |
| **Repositioning** | A bot given a new target re-picks its cover promptly instead of waiting out a two-second timer |
| **Survival** | A badly hurt bot gets behind something instead of standing in the open |
| **Flanking** | One bot is nominated to take a different angle when the crew can spare it |
| **Cover for a revive** | Enemies standing over a downed teammate are promoted, so the revive the engine already offers can be taken safely |

## What it will never do

Each of these has a test that reads the source and fails the build if it is ever
violated — see [`tests/test_balance.lua`](tests/test_balance.lua).

| Never | Why |
|---|---|
| Touch `tweak_data` | Damage, health, accuracy, spread, detection range and reload speed all live there, and it is global — changing it would buff the police too |
| Touch `CopActionShoot` | Spread, falloff, aim delay and burst length. Reaching in there is the difference between a tactics mod and an aimbot |
| Raycast or check visibility for itself | The mod reasons **only** about enemies the bots have already detected through the engine's own perception. An enemy nobody has seen does not exist to it |
| Move, warp or teleport a unit | Bots walk there like everyone else |
| Send a single network message | Nothing to desync, nothing to version, no achievement or save impact |
| Run on the police | The one seam shared with enemy AI is guarded by logic-table identity, and a Joker (which runs cop logic) stays untouched too |
| Argue with a player's shout, or with mission scripting | Both outrank anything this mod wants |
| Issue an objective to a bot | Reviving, travelling and objectives are the engine's, and it already does them properly |

**No bot shoots faster, straighter or further than vanilla, sees anything it has
not already detected, or gains an ability it did not have.** The mod only changes
which of the things a bot can already do it chooses to do.

Specials are identified by `char_tweak.priority_shout` — the engine's own
criterion, the field `TeamAILogicAssault.find_enemy_to_mark` uses to decide what
is worth shouting about. That covers Bulldozers, Tasers, Cloakers, snipers,
medics and the marshal variants. (The tempting-looking `is_very_dangerous` flag
is *not* the answer: `coplogicbase.lua:795` sets it for Tasers and Cloakers only,
so reading it alone misses every Bulldozer.)

---

## Loud only — and what that actually means

Most mods that claim to be "loud only" idle during stealth. This one does not
install itself at all.

The seams are registered at load but written to the engine only on the **first
alarm**. A stealth-only heist therefore leaves every game function byte-for-byte
as it found it, which is a property you can test rather than a claim you have to
take on faith — and `tests/test_load_smoke.lua` does exactly that, running three
thousand frames of a stealth heist and comparing an engine fingerprint before and
after.

The gate is open only when **all** of these hold:

- the mod is enabled
- the budget has not switched it off
- you are the host
- there is a group AI state to read
- stealth is over (`whisper_mode` is false)
- the alarm is actually up (`enemy_weapons_hot` is true)

Both of the last two are required. Levels with no stealth phase start with
`whisper_mode` already false, so reading that alone would open the gate while the
crew is still walking in through the front door.

If the heist re-enters stealth, the gate shuts again and every wrapper falls
straight through to vanilla.

## Requirements

- **SuperBLT** (`blt_version: 2`)
- **Host only.** A client instance is completely inert — it never even patches.
- No other mod. This is standalone.

## Install

Drop the `Enhanced Team AI (loud)` folder into `PAYDAY 2/mods/`.

## Configuration

Everything is on by default and there is nothing you need to configure. The
options page (BLT Options → Enhanced Team AI (loud)) offers:

- **Three profiles** — Conservative (closest to vanilla), Balanced (default),
  Tactical (coordinates hardest), applied with a button
- **Every behaviour individually switchable**, in case you dislike one
- **Tuning** — planning interval, frame budget, burst discipline, focus strength,
  threat horizon, protection radius
- **Debug logging**, off by default

A profile only changes tuning values. It never switches a behaviour off — those
toggles are yours.

## Diagnostics

```lua
EnhancedTeamAILoud.report()    -- what the crew has been told to do, and why
EnhancedTeamAILoud.selftest()  -- is this install intact
```

`report()` is also a button on the options page. If the mod appears to be doing
nothing, it will tell you exactly why — "stealth is still live", "no alarm yet",
"client: combat decisions are made on the host", and so on.

## Performance

The mod plans four times a second during loud and nothing at all otherwise. The
per-frame cost outside a firefight is a single number comparison.

It measures its own tick and gives work up in a fixed order as it gets expensive:
reuse the last target matrix, then skip the planner entirely (bots fall back to
vanilla targeting), then detach for the rest of the heist and say so once.
Levels one and two are reversible; detachment is not, because by then the mod has
concluded it is the problem.

## Compatibility

- **Three engine seams**, each of which calls whatever function it found at
  install time. A mod that patched before us keeps working underneath.
- Installing on the first alarm rather than at load makes this mod the outermost
  wrapper, which is the friendliest position for everything else.
- **Auto Loot Bots**: detected automatically. If present, this mod registers as a
  combat provider so the two do not fight over the same bot, and the rescue
  behaviour switches itself off because Auto Loot Bots owns bot objectives. It is
  never a dependency — with Auto Loot Bots absent nothing changes.

## Honest limits

Three things in the original brief are not implemented as features of this mod,
and saying so is better than shipping something fragile:

- **Reviving.** The engine already does it, and does it properly:
  `TeamAILogicDisabled._register_revive_SO` publishes a revive special objective
  the moment a bot goes down, and `PlayerBleedOut._register_revive_SO` does the
  same for a downed player. Both carry the nav segment, act variant, duration,
  followup objective and cancellation callbacks a revive actually needs. This mod
  contributes cover fire for that revive — clearing what is standing over the
  casualty — and does not nominate a rescuer of its own.
- **Equipment usage.** Vanilla bots deploy nothing — no ammo bags, no doctor
  bags, no ECMs. Making them do so requires injecting an interaction objective
  that can race mission scripting, so it is deliberately out of scope.
- **Ammunition management.** Bots have no finite reserve, so there is no number
  to manage. What is delivered is burst-waste avoidance: not spending a magazine
  on a shield face-on or on something a teammate has already killed.

"Flanking" is a role assignment that changes which angle a bot is scored toward
and how readily it takes cover. It does not drive custom pathing; the mod does
not move bots itself, and issues no objectives at all.

## Tests

```bash
pip install lupa
python tests/run.py
```

383 tests, running under LuaJIT 2.1 — the same dialect the game uses — with no
game running and no native Lua toolchain. The ones worth knowing about:

| Test | Guards |
|---|---|
| `test_load_smoke.lua` | A whole stealth heist leaves the engine untouched |
| `test_balance.lua` | Reads the source: no `tweak_data`, no raycasts, no network, no teleports, no placeholders, no `error()` or `assert()` anywhere, and every setting is actually consulted |
| `test_boundaries.lua` | The layer DAG, one global, one patch-writing module |
| `test_determinism.lua` | Shuffled input order never changes the plan |
| `test_cover.lua` | The shared seam never fires on police or Jokers |
| `test_overhead.lua` | The hot path is a lookup, not a search, and allocates nothing |
| `test_patch.lua` | Containment preserves argument count, return count and nil holes |
| `test_menu_coverage.lua` | Every setting has an option, and every callback the page names actually resolves |

## Documentation

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — how it is put together
- [`docs/BALANCE.md`](docs/BALANCE.md) — where the line is, and why
- [`docs/SEAMS.md`](docs/SEAMS.md) — the three engine functions it touches
