-- Objective Intelligence Highlight :: HUD marker presentation
--
-- The fallback path for objective targets that cannot carry an outline. Mission
-- interactions are frequently `interaction_dummy` units spawned by
-- ElementInteraction: they exist, they are network-synced, they hold the real
-- interaction -- but they have no renderable geometry, so a contour on one draws
-- nothing. Vanilla shows only a prompt icon for these.
--
-- This is a rendering decision and nothing more. A marker is created for a target
-- the detection layer already decided is valid, it carries that target's category
-- colour, and it lives and dies with the target. No position lists, no proximity
-- search for a nearby prop, no separate way of deciding what matters.
--
-- Everything goes through the base game's HUDManager waypoint API. `add_waypoint`
-- removes any existing waypoint under the same id first, so an update is simply a
-- re-add.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log
local Guard = OIH.guard
local Config = OIH.config
local Palette = OIH.palette

OIH.waypoint = OIH.waypoint or {}
local Waypoint = OIH.waypoint

-- our waypoint id -> { category, key }
Waypoint._owned = Waypoint._owned or {}

-- Waypoint ids are namespaced so `remove_waypoint` can never reach a mission's
-- own waypoint, and so a leaked marker is identifiable in a HUD dump.
function Waypoint.id_for(key)
	return C.WAYPOINT_PREFIX .. tostring(key)
end

local function hud()
	return Guard.manager("hud")
end

-- Tint the marker's icon as well as its arrow. `add_waypoint` colours the arrow
-- and the distance text from `data.color` but always builds the icon bitmap
-- uncoloured, so the icon is tinted afterwards through the documented
-- `get_waypoint_data` accessor. Best-effort: a failure here costs the icon tint
-- and nothing else.
local function tint_icon(manager, id, color)
	if not color then return end
	local ok, data = Guard.invoke(manager, "get_waypoint_data", id)
	if not ok or type(data) ~= "table" then return end
	Guard.invoke(data.bitmap, "set_color", color)
end

-- Create or update the marker for `key`. Returns true when a marker is present
-- afterwards.
function Waypoint.apply(key, category, position)
	if not Config:get("use_waypoint_fallback") then return false end
	if position == nil then return false end

	local manager = hud()
	if not manager then return false end

	local id = Waypoint.id_for(key)
	local color = Palette.color(category)

	local ok = Guard.invoke(manager, "add_waypoint", id, {
		distance = true,
		state = "sneak_present",
		present_timer = 0,
		icon = C.WAYPOINT_ICON,
		position = position,
		color = color,
		-- REQUIRED. `HUDManager:save` copies `init_data` for every waypoint where
		-- `not data.no_sync` (hudmanager.lua:2079-2085), and `HUDManager:load`
		-- re-adds them (:2091-2094). Without this flag the mod's markers enter
		-- savegames and host-migration state and come back as orphans -- present on
		-- the HUD but absent from `_owned`, so nothing can recolour or remove them.
		-- Vanilla's own transient marker sets the same flag (waypointext.lua:41).
		no_sync = true,
	})
	if not ok then
		Log:debug("could not add HUD marker %s", id)
		return false
	end

	tint_icon(manager, id, color)
	Waypoint._owned[id] = { category = category, key = key }
	return true
end

function Waypoint.release(key)
	return Waypoint.release_id(Waypoint.id_for(key))
end

function Waypoint.release_id(id)
	if not Waypoint._owned[id] then return false end
	Waypoint._owned[id] = nil

	local manager = hud()
	if manager then Guard.invoke(manager, "remove_waypoint", id) end
	return true
end

function Waypoint.release_all()
	local n = 0
	for id in pairs(Waypoint._owned) do
		if Waypoint.release_id(id) then n = n + 1 end
	end
	Waypoint._owned = {}
	return n
end

function Waypoint.owns(key)
	return Waypoint._owned[Waypoint.id_for(key)] ~= nil
end

function Waypoint.count()
	local n = 0
	for _ in pairs(Waypoint._owned) do n = n + 1 end
	return n
end

return Waypoint
