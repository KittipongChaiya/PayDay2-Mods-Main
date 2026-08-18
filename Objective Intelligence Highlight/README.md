# Objective Intelligence Highlight

A SuperBLT mod for PAYDAY 2 that highlights the mission objects that actually
matter **right now**, in colours that tell you what they are.

It does not outline every candidate. When a heist has four computers and only one
is hackable, one is highlighted. When Cook Off wants a specific ingredient, only
that ingredient source lights up. The mod does not guess which one that is — it
reads it out of the game.

## What gets highlighted

| Colour | Category | What it means |
|---|---|---|
| Cyan | **Collectible** | Something you pick up and carry: keycards, planks, thermite, crowbars, saw blades, gas cans, mission equipment |
| Yellow | **Current objective** | Using this advances the objective the HUD is showing you right now |
| Violet | **Advances the heist** | A real step forward, but not the task you are currently being given |
| Green | **Optional** | Pays out — loot, XP, an achievement — without advancing the plot |
| Red | **Escape** | Triggering this ends the heist |
| Grey | **Finished** | Already used. Hidden by default |

Every colour is configurable, and every category can be switched off on its own.

## How it decides

Two generic mechanisms, no per-heist data of any kind:

1. **Live interaction state.** Mission scripts activate the interaction on the
   correct object and deactivate it on every wrong one — that is how the base
   game already decides which fuse box works. The mod reads that state rather
   than reproducing the decision. It is also network-synced by vanilla, so a
   client sees the same answer the host does.

2. **Mission-script analysis.** For each live interaction, the mod walks the
   mission element graph outward from it and asks whether anything significant
   happens — an objective element, the end of the heist, a piece of equipment, a
   loot secure. That is what separates the fuse box that advances the heist from
   the ATM that does not, and it works on any heist, vanilla or DLC, because it
   reads the heist's own script.

An interactable is linked to the script by one of three exact lookups, never a
proximity guess: the host's direct mission-element link, the exact spawn position
of a mission interaction dummy (which is how a client resolves the same object),
or the sequence triggers watching a world-placed prop's editor id — the last being
the only route to a safe, valve or fuse box that carries its own interaction.

The walk only follows edges the script says will actually run. An element that
merely *becomes eligible* — a toggle enabling something — counts for what it is,
but the walk stops there, because enabling is not executing. A step behind a
toggle the mission has not flipped yet stays dark: you cannot see the next stage
before the game shows it to you. There is a setting to override this, and it is
clearly labelled as a spoiler.

## Outlines and markers

Most objective objects are ordinary props and get an outline through the base
game's contour system.

Some are not. A lot of mission interactions in PAYDAY 2 are invisible
`interaction_dummy` units — they hold a real interaction but have no geometry, so
an outline on one draws nothing (vanilla shows only a prompt icon for these). For
those, and only those, the mod places a HUD marker at the interaction's own
position, in the same category colour.

That is purely a rendering decision. Detection is one system; whether a target
ends up as an outline or a marker changes nothing about whether it was detected.
The mod never searches for a nearby prop to attach an outline to.

## Compatibility and safety

- **Client-side and purely visual.** No network messages are sent. Contours are
  added with the base game's `sync = false` path, so no contour traffic is
  generated and unmodded peers are unaffected.
- **No gameplay effect.** The contour presets carry no damage bonus and no
  `trigger_marked_event`, so no mission `marked` / `unmarked` event fires and
  nothing achievement-related is touched.
- **Save-compatible.** Two separate mechanisms had to be handled, and both are:
  `ContourExt:save` only persists contours that are both synced and element-owned,
  which the mod's never are; and every HUD marker is created with `no_sync = true`,
  which is what keeps it out of `HUDManager:save` and therefore out of savegames
  and host-migration state.
- **No base-game files are modified.** Everything is a SuperBLT `PostHook`, so
  other mods hooking the same methods keep working.
- **Costs nothing per frame.** The presets are inert (no fade, no flash, no
  raycast), which leaves the engine's per-unit contour update disabled. There is
  no polling anywhere: work happens only when the game says something changed.

## Settings

Reachable from **Options → Mod Options → Objective Intelligence Highlight**.

| Setting | Default | Notes |
|---|---|---|
| Enable | on | Master switch; off removes everything the mod added |
| Highlight collectible items | on | Includes loot bags |
| Highlight objective targets | on | Covers current / advances / optional / escape |
| Highlight body bags | off | Bodies and hostages are carryables too |
| Highlight bags players dropped | off | Turn on to find a bag you left behind |
| Keep showing finished targets | off | |
| Reveal upcoming objectives | off | **Spoilers.** Shows steps the heist has not exposed |
| Marker for un-outlinable targets | on | The HUD-marker fallback |
| Maximum markers | 6 | Nearest are kept. Outlines are never limited |
| Keep vanilla aim feedback | on | Flash white while aiming, as the base game does |
| Colour, per category | see table | Eight named colours |
| Log detail | 2 (warnings) | Raise before reporting a problem |
| Log unresolved interactions | off | For adapter authors |

Settings are stored in `<SavePath>/objective_intelligence_highlight.txt`. Colours
in that file are plain `r,g,b` triples in 0..1, so you can set a colour the menu
cannot name — the menu slider will overwrite it next time you move it.

## For a heist the generic rules cannot place

The mod's answer to an awkward heist is to say so, not to guess. Turn on **Log
unresolved interactions**, or press **Print diagnostic report**, and the log will
list the live mission interactions it could not classify.

If one genuinely needs heist-specific judgement, that is what the adapter API is
for. v1.0.0 ships the API and no adapters. See [docs/ADAPTERS.md](docs/ADAPTERS.md).

## Development

Architecture and the reasoning behind the design choices:
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

```bash
pip install lupa
python tests/run.py            # or: luajit tests/run_tests.lua

OIH_ONLY=test_graph.lua python tests/run.py   # one file while iterating
```

The suite runs under LuaJIT 2.1 (Lua 5.1 semantics — what the game uses) and
needs no game installation. Engine contact is confined to a handful of thin
modules, so the decision logic is covered headlessly.
