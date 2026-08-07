# All Perk Decks Active

A [SuperBLT](https://superblt.znix.xyz/) mod for PAYDAY 2 that makes the upgrades
of **every perk deck** active at the same time, while leaving the perk-deck screen
and your savegame completely untouched — only the deck you actually equipped still
shows as equipped.

## How it works

The mod does **not** edit any game files. On load and whenever you change your
specialization, it walks every perk deck defined in the game's tweak data and
acquires each deck's upgrades through the game's own `UpgradesManager`, under a
private identifier (`"AllPerkDecksActive"`).

Key properties, all verified against the game's own code:

- **Savegame-safe.** The game never writes acquired upgrades to disk
  (`UpgradesManager:save`, `PlayerManager:save`, and `SkillTreeManager:save` all
  omit the runtime upgrade tables). Everything this mod does is runtime-only and
  is rebuilt from scratch on each boot — so it cannot corrupt your save, and it
  re-applies automatically every time.
- **UI-safe.** The mod never touches `SkillTreeManager._global`, which is what the
  perk-deck screen reads. Your equipped deck, points, and tiers display exactly as
  vanilla.
- **Correct value merging, for free.** The game already merges upgrade levels with
  `math.max` (and `+1` for incremental upgrades). The mod only decides *which*
  upgrades are acquired; it never does arithmetic on their values, so additive and
  multiplicative upgrades behave exactly as the game intends.
- **No double-counting.** The mod only acquires an upgrade that nobody currently
  holds, and it releases its own copies just before the game re-acquires the same
  ids (on deck switch, tier purchase, or multi-choice change). This matters because
  22 perk-deck upgrades are "incremental" and would otherwise stack too high.
- **Future-proof.** Decks, tiers, upgrade ids, and multi-choice branches are read
  from tweak data at runtime. No deck id or upgrade id is hardcoded, so decks added
  by future updates — and DLC / Copycat / Leech decks — are picked up automatically.
  DLC-locked upgrades you don't own are skipped quietly.

## Installation

1. Install [SuperBLT](https://superblt.znix.xyz/) if you haven't already.
2. Copy the `All Perk Decks Active` folder into your PAYDAY 2 `mods` folder:
   `.../steamapps/common/PAYDAY 2/mods/All Perk Decks Active/`
3. Launch the game. The mod loads automatically.

## Options

Found under **Options → Mod Options → All Perk Decks Active**:

| Option | Default | Effect |
|---|---|---|
| Enable All Perk Decks Active | On | Master switch. Off = vanilla (only your equipped deck). |
| Apply in multiplayer lobbies | On | Off = apply only offline or while hosting a private lobby. |
| Verbose logging | Off | Detailed per-upgrade trace to the log, for troubleshooting. |
| Re-apply now | — | Manual re-apply button (normally unnecessary). |

Settings are saved to `all_perk_decks_active.json` in SuperBLT's mod-save folder.

### A note on multiplayer

Perk decks grant some **team upgrades** that boost your whole crew. With "Apply in
multiplayer lobbies" on, those apply in public lobbies too and will affect other
players. This mod does not hide itself from other players. Use in public lobbies at
your own discretion; consider the private/offline setting if you want to keep the
effect to yourself.

## File layout

```
All Perk Decks Active/
├── mod.txt              SuperBLT manifest (hooks lib/managers/skilltreemanager)
├── lua/
│   ├── bootstrap.lua    Entry point; loads modules and does the initial apply
│   ├── core.lua         Namespace, settings load/save, logging
│   ├── applier.lua      apply_all / remove_all — the acquisition logic
│   ├── hooks.lua        Pre/Post hooks on the four SkillTreeManager entry points
│   └── menu.lua         Options page (MenuHelper builder)
├── loc/
│   └── english.txt      Localization strings
└── README.md
```

## Compatibility

- Hooks only `SkillTreeManager` methods and reads `UpgradesManager` / `PlayerManager`
  / `tweak_data`. It does not overwrite any game function's behavior, so it composes
  cleanly with most other mods.
- Requires SuperBLT (uses `Hooks:PreHook`/`PostHook`, `MenuHelper`, `ModPath`,
  `SavePath`). On the standard BLT the menu may not appear, but the core mod still
  runs.

## License

Provided as-is, for personal use.
