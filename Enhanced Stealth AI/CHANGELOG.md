# Changelog

All notable changes to Enhanced Stealth AI are recorded here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [semantic versioning](https://semver.org/spec/v2.0.0.html).

## 1.0.1

### Fixed

- **Settings did not survive leaving or entering a heist.**
  `menu/enhanced_stealth_ai.json` had SuperBLT's two value fields the wrong way
  round. In that schema `value` is the *key* to read from the data table handed
  to `MenuHelper:LoadFromJsonFile` and `default_value` is the literal fallback;
  the menu instead put the literal in `value` (`1`, `true`, `false`, `2`) and
  declared no `default_value` at all. SuperBLT's lookup
  (`data_table[item.value]`) therefore never matched, and all four options were
  built with a value of `nil`.

  PAYDAY 2 re-execs the whole Lua state on each setup change
  (`coresetup.lua:490` — only `Global` survives), so the mod is torn down and the
  menu repopulated on every lobby↔heist transition. Each transition rebuilt the
  options with no values.

  The literals happened to match the defaults, which is why a fresh install
  looked correct and only a *changed* setting appeared to vanish.

  The saved `.cfg` and the persistence code were never at fault. The damage came
  from the menu also being the *write* path: adjusting an option that had been
  built with `nil` wrote that value back through `Config:set`. Anyone who
  re-adjusted their options in-game should set them once more after updating.

- **Settings were only written when the menu was closed via Back.** Each setter
  now persists immediately. The back callback alone loses the change whenever the
  menu is left another way, and anything unsaved when the Lua state re-execs is
  simply gone.

### Changed

- The menu's value table is now a live view over the settings
  (`Config:menu_view`) rather than a snapshot taken when the menu is registered.
  SuperBLT reads that table inside a deferred hook closure, so a snapshot can be
  read back after the values have moved on.
- `lua/menu.lua` no longer keeps its own copy of the log-level ordering; it reads
  `Log.LEVEL_NAMES`, and the profile ordering comes from `Profiles.index_of`.

### Tests

- `tests/test_menu_binding.lua` — replays SuperBLT's own item-resolution loop
  verbatim against the real menu file, asserts every setting in the config schema
  is reachable from the menu, and checks settings survive a simulated state
  re-exec. It also parses every hook script `mod.txt` declares: `run.lua` loads
  the four AI hooks but never `lua/menu.lua`, so nothing had syntax-checked it.
- `tests/run.py` — runs the suite under bundled LuaJIT 2.1 via `lupa`, matching
  the sibling mods. It supplies `SavePath`, which the game provides and
  `Config:save`/`load` need; without it persistence silently no-ops and any
  settings test would be vacuous.
- `tests/support/json.lua` — real JSON parse, so the menu file is validated
  structurally rather than by substring match.

## 1.0.0

Initial release.
