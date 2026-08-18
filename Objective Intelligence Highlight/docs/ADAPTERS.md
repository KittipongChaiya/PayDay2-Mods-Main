# Writing an adapter

An adapter is an escape hatch, not a second detection system.

Objective detection is entirely generic — live interaction state plus mission
script analysis — and it is meant to stay that way. If a heist defeats the generic
rules, the mod's answer is to log the unresolved case, not to guess. An adapter is
how somebody who has studied that specific heist supplies the missing judgement.

**v1.0.0 ships the API and no adapters.** If you are considering writing one,
please first check whether the generic system is simply missing information —
that is a bug worth fixing in the core, and it fixes every heist at once.

## Diagnosing first

Turn on **Log unresolved interactions** in the options page, or press **Print
diagnostic report**, and play the part of the heist that misbehaves. You will get
lines like:

```
unresolved: tweak=gen_int_thermite_rig element=100244 (ElementInteraction) -- no significant chain
unresolved: tweak=hold_take_keycard element=nil (unlinked) -- no mission element resolved
```

- `no significant chain` — the element resolved, but nothing the mod considers
  significant is reachable from it through enabled elements.
- `analysis truncated` — the walk hit its depth or visit bound.
- `no mission element resolved` — the interactable could not be matched to an
  element at all (common for props with their own interaction extension).

## The contract

```lua
ObjectiveIntel.adapters.register("my-heist-adapter", {
    resolve = function(ctx)
        -- return nil for "no opinion", or a map of candidate key -> verdict
    end,
})
```

`resolve` is called once per evaluation pass. It receives a context table:

| Field | What it is |
|---|---|
| `ctx.graph` | The mission element index (`node`, `class_of`, `successors`, `enabled`, `elements_of_class`, `nodes_for_unit_id`) |
| `ctx.mission_state` | The objective mirror (`is_active`, `is_completed`, `active_ids`) |
| `ctx.active_objectives` | Sorted array of currently active objective ids |
| `ctx.candidate_count` | How many interactables are being watched |

It returns either `nil`, or a table keyed by candidate key whose values are:

| Verdict | Effect |
|---|---|
| `{ drop = true }` | Remove this candidate from the set |
| `{ category = "primary" }` | Re-categorise it (any of the six categories) |

## What an adapter cannot do

These are enforced by the API, not merely documented:

- **It cannot introduce a candidate.** A key the generic pass did not produce is
  ignored. An adapter narrows and re-labels; it does not detect.
- **It cannot change `exposed`.** The visibility policy runs *after* adapters, so
  an adapter can never reveal a target the mission has not legitimately made live.
  Only the player's own spoiler setting can do that.
- **It cannot propose an unknown category.** Unrecognised values are rejected and
  the original category is kept.
- **It cannot break the mod.** An adapter that raises, returns junk, or returns a
  malformed verdict is ignored with a log line; the other adapters still run.

## Rules of the road

- **Be deterministic.** Adapters run in sorted id order, and each sees the result
  of the previous one. Do not depend on registration order or on wall-clock time.
- **Fail closed.** If your adapter is not confident, return `nil`. No opinion is
  always a valid answer and costs nothing.
- **Scope yourself.** Check the level before acting — `ctx.graph` and
  `ctx.mission_state` describe the current heist. An adapter that returns verdicts
  on every heist is a bug.
- **Do not re-implement detection.** If you find yourself listing unit names or
  coordinates, the generic system probably needs the fix instead.

## Registering

Load your adapter from your own SuperBLT mod, after this one. Guard the namespace,
because the player may not have it installed:

```lua
if _G.ObjectiveIntel and _G.ObjectiveIntel.adapters then
    _G.ObjectiveIntel.adapters.register("my-heist-adapter", {
        resolve = function(ctx)
            if not ctx.mission_state:is_active("obj_the_awkward_one") then
                return nil
            end
            -- ... your judgement here ...
        end,
    })
end
```

`register` returns `false` and logs when the id or definition is invalid.
Re-registering the same id replaces the previous adapter, so a reload is
idempotent. `unregister(id)` removes it.

With no adapter registered the whole layer is a single `next()` check per
evaluation pass, so the extension point costs nothing when unused.
