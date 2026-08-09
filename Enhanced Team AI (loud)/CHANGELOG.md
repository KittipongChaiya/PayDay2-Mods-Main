# Changelog

## 1.1.2

### Fixed

- **Second crash on the loading screen**, this one self-inflicted:

      FATAL ERROR: mods/Enhanced Team AI (loud)/lua/gate.lua:119:
      no group AI state to listen to

  `gate:register_listener()` used `error()` to signal "there is no group AI
  state yet". That is not a failure -- it is the normal condition outside a
  heist, and the call happens while `lib/setups/networkgamesetup` is being
  required during engine start-up, long before one exists.

  The raise was already inside `U.try`'s `pcall`, and the game died anyway. The
  mod's own log line read `[ERROR][gate.register_listener] nil`: `pcall` came
  back with a **nil** error object despite a string having been raised, which
  means SuperBLT intercepts `error()` at the C++ layer during its hook-file load
  phase and the Lua `pcall` never gets control of it. Containment does not help
  there. Not raising is the only fix.

  `register_listener` now returns `false` quietly, and the controller tick
  retries until a state exists.

- **Three more raises used as control flow**, found by auditing for the same
  mistake:
  - `patch/apply.lua` raised twice purely to route an already-caught error into
    the logging path — on the hot path, every time a wrapper failed.
  - `core/config.lua` raised when the settings file could not be opened. An
    unwritable settings directory is a thing to report; the mod runs fine on
    defaults.

  All three now go through the new `U.report(context, message)`, which counts and
  logs a failure once per context and never raises. `U.try` is written in terms
  of it.

### Added

- **`tests/test_balance.lua` now enforces that no module raises at all** — no
  bare `error(`, no `assert(`. Verified to fail against the reverted fix.
  Alongside it, `tests/test_gate.lua` covers the exact crash conditions: no
  managers, no group AI state, a state that raises on access, and the retry
  succeeding once one appears. Registration failure is also asserted to be
  silent, because the pre-heist state is normal and should not fill the log.

## 1.1.1

### Fixed

- **Crash on the loading screen.** The options page named its callbacks on a
  private table instead of on `MenuCallbackHandler`, which is where the menu
  system actually resolves them. A missing name does not degrade to a dead
  button: `CoreMenuItem:set_callback_handler` builds
  `CoreEvent.callback(handler, handler, name)`, and the engine's own error path
  for a missing name calls `class_name()`, which asserts
  `core:_lookup(...) is for debugging only!` and takes the game down before the
  main menu appears.

  Callbacks are now registered on `MenuCallbackHandler`, one uniquely named
  function per setting generated from the schema, matching the pattern of a mod
  in this repository that is known to work. `tests/test_menu_coverage.lua` now
  executes `menu.lua` under a stand-in for BLT, fires the
  `MenuManagerInitialize` hook and resolves every callback the JSON names —
  verified to fail against the old code. It previously only grepped `menu.lua`
  for the name, which the broken version passed.

- The profile selector is three buttons rather than a `multiple_choice` item.
  No mod in this repository known to work uses that item type; buttons are
  proven. Item ids are prefixed so they cannot collide in the shared menu
  namespace, and the JSON uses `default` rather than `default_value`.

- The alarm listener is retried from the controller tick. `boot.lua` registers
  it once at heist setup, and there is no group AI state to register it on
  before then; a failed attempt was never retried, which left the gate opening
  up to a tick late rather than on the alarm itself.

- `boot.lua` no longer assumes every module loaded. `init.lua` pcalls each one,
  so a partial load is a state the entry point has to survive.

## 1.1.0

Repairs found by a forensic audit against the decompiled game source. Three
shipped features did not work at all; the rest are correctness and overhead
fixes. Every change below was verified against a named line of the real source
before it was made.

### Fixed

- **Specials were never detected.** `is_special` was read from
  `attention.is_very_dangerous`, which `coplogicbase.lua:795` sets for `taser`
  and `spooc` **only** — so every Bulldozer, sniper and medic was scored as an
  ordinary cop, and the mod's headline behaviour did not exist. Now derived from
  `char_tweak.priority_shout`, the engine's own criterion
  (`teamailogicassault.lua:222`), with a second-tier bonus retained for the two
  the engine does flag.
- **The targeting seam returned a reaction the engine had clamped.** It handed
  back the contact's raw `settings.reaction` instead of the value
  `reaction_func` produces, bypassing the cool clamp
  (`teamailogicbase.lua:104`) and the stationary clamp (`:106`), and forcing cool
  or immobilised bots into combat states vanilla had kept them out of. It also
  fabricated slot 2 or 6 for every target, ignoring vanilla's 11–22 promoted band
  (`teamailogicidle.lua:1058`) and silently disabling the two `slot > 3` branches
  in `TeamAILogicAssault`.
- **Advice expired during a shed tick.** The retained plan was re-published with
  an absolute expiry from the tick that built it, so after two shed ticks every
  bot reverted to vanilla — during exactly the assault wave that caused the shed.
- **Corpses were modelled as casualties.** `record.status` was read as a boolean,
  but `GroupAIStateBase` writes `"dead"` (`:1627`, `:1885`) and `"removed"`
  (`:2980`) as well as `"disabled"`. Dead teammates now leave the roster, and only
  `"disabled"`/`"electrified"` count as down.
- **Patches survived across heists.** `Ctl:reset()` never called
  `patch:restore()`, so the wrappers stayed installed through the main menu and
  the next heist's stealth phase, and `selftest()` reported a broken install on
  every heist after the first.
- **The Auto Loot Bots handshake depended on load order.** `attach()` ran once at
  hook-load time and never retried; it is now retried from the heartbeat.
  `is_busy` also passed `nil` for the time, which skips the expiry check
  entirely, so expired advice kept a bot marked busy indefinitely.
- **`gate:evaluate` could raise inside an engine listener.** It runs inside
  `GroupAIStateBase:_call_listeners`, where an exception aborts the remaining
  listeners on that event — including `TeamAIBrain`'s own. Now contained.
- **The containment layer allocated on the hot path.** It packed a varargs table
  and two closures per call, on functions that run several times a second per
  bot. Now fixed-arity, allocating nothing, with a correct fallback for a wider
  call — and it no longer uses `#` on a table that can contain nil holes.
- **The options page read from the sparse override table**, so unset settings
  rendered from duplicated JSON defaults, and BLT's `values[key] or default`
  resolution turned a stored `false` back into `true`.

### Removed

- **`tactics/rescue.lua`.** It set a revive objective with no `nav_seg`, which
  `coplogictravel.lua:268` sends straight back to idle without moving — and it
  was redundant regardless: `TeamAILogicDisabled._register_revive_SO` and
  `PlayerBleedOut._register_revive_SO` already publish complete, cancellable
  revive special objectives. The mod now contributes cover fire for that revive
  and issues no objectives at all. The `rescue` setting and the `rescuer` role
  went with it.
- **`core/rng.lua`**, which nothing drew from, and the unused geometry, logging
  and utility helpers alongside it.
- **A shed-ladder rung that sheds nothing.** `should_run` had one call site, so
  levels 0 and 1 were behaviourally identical. Both remaining stages are now
  asked about.

### Changed

- `tests/support/mock_game.lua` now derives `is_very_dangerous`, `is_shield` and
  `char_tweak` from a character name using the real `charactertweakdata.lua`
  values, and refuses a `record.status` the engine never writes. The previous
  harness let a test declare a Bulldozer "very dangerous" by hand, which is how a
  dead feature shipped with a green suite.

## 1.0.0

First release.

### Added

- **Loud gate.** The mod is active only on the host, only once stealth is over
  and the alarm is actually up. During stealth it does not idle — it never writes
  to a single engine function, which is asserted by a test that runs three
  thousand frames of a stealth heist and compares an engine fingerprint before
  and after.
- **Threat scoring** by how fast an enemy can hurt the crew rather than by
  distance: specials, incoming fire, recent alerts, called-out targets, and
  proximity to a player or a downed teammate.
- **Focus fire** with configurable concentration, so the crew converges on one
  target instead of three bots shooting three cops.
- **Burst discipline** — a switch cooldown per bot, with an override so a
  Bulldozer never has to wait out a burst timer.
- **Role assignment** — anchor, flanker, rescuer — with rescue outranking
  manoeuvre and a hurt bot never sent wide.
- **Survival cover.** A badly hurt bot takes cover vanilla would not have taken.
  One-directional: it can never talk a bot out of cover vanilla wanted.
- **Responsive repositioning.** A bot given a new focus brings the engine's own
  cover re-check forward instead of waiting out the full two seconds.
- **Rescue.** A nominated bot is sent to pick up a downed teammate or player,
  behind six independent guards.
- **Three behaviour profiles** (Conservative, Balanced, Tactical) and an
  individual switch for every behaviour.
- **Performance budget** with a four-step shed ladder ending in the mod detaching
  itself for the heist.
- **`report()` and `selftest()`**, on the console and on the options page.
- **Optional Auto Loot Bots integration** — registers as a combat provider when
  that mod is present, and never depends on it.
- 374 offline tests running under LuaJIT 2.1 via `python tests/run.py`.

### Engine surface

Three seams, each of which chains whatever function it found at install time:

- `TeamAILogicIdle._get_priority_attention` — team-AI exclusive
- `TeamAILogicAssault._upd_enemy_detection` — team-AI exclusive
- `CopLogicAttack._chk_wants_to_take_cover` — shared with the police, guarded by
  logic-table identity so it never fires on a cop or a Joker

Two BLT hooks (`gamesetup`, `menumanager`). One global. No network traffic.

### Not implemented, deliberately

- **Equipment usage.** Vanilla bots deploy nothing, and making them do so
  requires an interaction objective that can race mission scripting.
- **Ammunition management.** Bots have no finite reserve; what is delivered is
  burst-waste avoidance.

Both are documented in the README rather than shipped as something fragile.
