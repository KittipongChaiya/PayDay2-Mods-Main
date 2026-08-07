-- Auto Loot Bots :: manager base (v3 core)
--
-- The v3 architecture is a set of independent managers (task scheduling,
-- navigation, reservation, delivery, mission analysis, behaviour, stats, debug)
-- driven by a shared registry + event bus. This base gives each manager a
-- uniform lifecycle so the registry can drive them generically and third parties
-- can add their own managers through the same contract.
--
-- Lifecycle (all optional to override; defaults are no-ops):
--   init()            once, when registered
--   on_start()        each time a heist becomes active
--   on_stop()         when the active heist ends / the mod deactivates
--   on_reset()        explicit state reset (e.g. hot-reload)
--   tick(t, dt)       on each throttled controller scan
--   frame(t, dt)      every engine frame (keep cheap; e.g. overlays)
--   debug_draw()      draw diagnostics when the debug overlay is on
--
-- Managers do not have to derive from this base -- the registry calls any of
-- these methods only if present -- but deriving gives sane defaults and a clear
-- template. Subscribing to events is done directly via ALB.events in on_start.

local ALB = _G.AutoLootBots

ALB.Manager = ALB.Manager or {}
local Manager = ALB.Manager
Manager.__index = Manager

-- Construct a manager with the given unique name. `enabled` gates whether the
-- registry drives it (managers can flip it at runtime from settings).
function Manager.new(name)
	assert(type(name) == "string" and name ~= "", "Manager.new: a non-empty name is required")
	return setmetatable({ name = name, enabled = true }, Manager)
end

function Manager:init() end
function Manager:on_start() end
function Manager:on_stop() end
function Manager:on_reset() end
function Manager:tick(_t, _dt) end
function Manager:frame(_t, _dt) end
function Manager:debug_draw() end
