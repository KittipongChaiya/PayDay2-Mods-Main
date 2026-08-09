# Dynamic Negotiation System

A SuperBLT mod for PAYDAY 2. Law enforcement exhausts hostage negotiation before
escalating — and how far they will go depends on what you are actually holding.

Vanilla already models this, but only barely: hold any hostage at all and the
police wait a flat 30 seconds longer before an assault (10 on Death Sentence).
One hostage and twelve are worth exactly the same. This mod replaces that flat
number with a continuously computed **negotiation value**, and lets it drive four
levers the base game already provides.

Nothing here requires behaviour the engine cannot do. There are no new AI states,
no custom network messages, no changes to spawns, missions or objectives — just the
existing assault cycle, with the police weighing what they stand to lose.

---

## What it does

**Negotiation leverage** is recomputed at the base game's own assault-cycle
boundaries from:

| Input | Effect |
|---|---|
| Hostage pool | Civilians, cuffed officers and converted cops, each weighted differently; specials weigh more still. **Saturating** — a bigger pool always helps, but never proportionally |
| Crew in custody | More leverage: there is something concrete to trade for |
| Assault pressure | Each completed assault and each crew member downed erodes leverage — police patience runs out |
| Difficulty | Higher difficulties grant less relief |
| AI director state | An active firefight is a worse moment to be talking than a stand-off |
| Leverage already spent | Each completed trade consumes leverage, which recovers over time |

That value then drives:

1. **A longer stand-off before an assault.** Extends the base game's own hostage
   hesitation, so the anticipation countdown, Bain's radio chatter and the HUD are
   all derived from the extended value in one consistent pass.
2. **A longer control window between assaults** — the quiet period in which trades
   actually happen. Purely additive on top of whatever the base game scheduled.
3. **A softer assault.** Fewer attackers committed at once. Spawn tables, unit
   types and the total force pool are untouched: intensity changes, composition
   does not.
4. **Negotiations that continue under fire.** With high leverage, trades keep
   running during an assault instead of being suspended until the police pull back.

### Why it cannot stall a heist

Three independent brakes, any one of which is enough:

- Leverage **saturates**, so twenty hostages are worth well under four times what
  five are.
- **Patience erodes** with every assault and every down, capped so a long heist
  degrades toward vanilla rather than dropping off a cliff.
- Each trade **spends** leverage, and a **hard per-heist ceiling** (240 seconds by
  default) caps the total time the mod may ever add. Once it is reached, the mod
  stops adding time however many hostages you hold.

---

## Install

Copy the `DynamicNegotiationSystem` folder into `PAYDAY 2/mods/`. Requires
[SuperBLT](https://superblt.znix.xyz/). No other mods or frameworks needed.

Only the **host** needs it. Clients need nothing, and a lobby where only some
players have it works correctly.

---

## Configuration

24 parameters under **Options → Mod Options → Dynamic Negotiation System**, grouped
into hostage weighting, how the pool becomes leverage, how leverage runs out, lever
caps, trading under fire, and diagnostics. Every value is validated and clamped on
the way in, so no menu setting can put the mod into a bad state.

See [docs/TUNING.md](docs/TUNING.md) for what each one does to the curve, and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the pieces fit together.

The defaults are deliberately conservative: noticeably more negotiation with a real
hostage pool, and indistinguishable from vanilla without one.

---

## Compatibility

**With other mods.** Only `Hooks:PreHook` and `Hooks:PostHook` are used — never
`OverrideFunction`, never a raw function replacement. Other mods hooking the same
methods still run, in either order. The control-window lever is *additive* on
whatever the previous hook decided, so a mod that retunes assault delays composes
rather than conflicts.

**Networking.** Host-authoritative, with no custom network messages. The one
client-visible change rides the base game's own `set_trade_countdown` broadcast, so
every peer's custody timer stays in step. The mod never writes `respawn_penalty` —
clients tick that value themselves, and a host-side change would desync every
custody timer on screen.

**Saves.** Nothing is written to the save game. Session state is rebuilt from live
game state, so mid-heist saves, loads, and removing the mod all behave.

**Achievements.** Score, kills, objectives and unlock conditions are untouched;
only pacing changes. Achievements that are *sensitive to assault timing* will be
easier or harder to attempt in the same way any difficulty setting affects them —
none become ineligible.

### It falls back to exact vanilla when

on a client · in stealth · in hunt mode · in Skirmish · when a mission script owns
the assault cycle · when the group AI state is not one it recognises · when no
hostages are held · when the per-heist budget is spent · when it is switched off.

"Exact" is meant literally and is enforced by a test: in every one of those cases
all four lever outputs are the identity and no engine value is written.

---

## Diagnostics

Run `DynamicNegotiation.selftest()` in the BLT console during a heist for a live
report: current leverage, what each lever would do with it, the budget consumed,
which capabilities were detected, and whether the mod is holding any override it
should already have released.

Raise **Debug Logging** in the options for a running commentary. It is off by
default and costs one integer comparison per call site when off.

---

## Development

```bash
python tests/run.py          # 240 tests, headless, no game required
```

The suite runs under a real LuaJIT 2.1 — the same Lua PAYDAY 2 uses — via the
`lupa` package (`pip install lupa`). With a native LuaJIT on PATH you can instead
run `luajit tests/run_tests.lua` from the mod directory.

The decision core (`lua/negotiation/`) is pure: it takes a plain snapshot table and
returns numbers, with no access to the game at all. `lua/runtime/snapshot.lua` is
the only module that reads live state. That boundary is what makes the whole
formula verifiable offline, and a test enforces it rather than trusting review.
