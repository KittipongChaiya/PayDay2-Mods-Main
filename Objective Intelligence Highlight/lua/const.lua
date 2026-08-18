-- Objective Intelligence Highlight :: shared vocabulary
--
-- Every name the rest of the mod agrees on lives here: highlight categories, the
-- mission-element classes that make a chain "significant", the contour preset
-- names we register into ContourExt, and the small set of tuning constants that
-- are not worth a menu entry.
--
-- Nothing in this file touches the engine, so it loads first and is safe to read
-- from anywhere, including the headless test suite.

local OIH = _G.ObjectiveIntel

OIH.const = OIH.const or {}
local C = OIH.const

--============================================================================
-- highlight categories
--============================================================================
-- The semantic bucket a target falls into. The category drives the colour, and
-- the colour is the only thing that differs between the contour and the HUD
-- marker presentation paths -- a target's category never depends on how it will
-- be drawn.
C.CATEGORY = {
	COLLECTIBLE = "collectible",
	PRIMARY = "primary",
	SECONDARY = "secondary",
	OPTIONAL = "optional",
	ESCAPE = "escape",
	COMPLETED = "completed",
}

-- Iteration order for anything that presents categories to the user (menu,
-- diagnostics). pairs() over CATEGORY would be non-deterministic.
C.CATEGORY_ORDER = {
	C.CATEGORY.COLLECTIBLE,
	C.CATEGORY.PRIMARY,
	C.CATEGORY.SECONDARY,
	C.CATEGORY.OPTIONAL,
	C.CATEGORY.ESCAPE,
	C.CATEGORY.COMPLETED,
}

--============================================================================
-- mission-element significance
--============================================================================
-- Reaching one of these classes by following a mission element's `on_executed`
-- chain is what makes an interaction "mission relevant". The value is the *kind*
-- recorded for that hit; category resolution reads the kind set, never the class
-- names, so adding a class here never changes downstream logic shape.
--
-- Class names are the game's own (including `ElementAwardAchievment`, which is
-- misspelled in the base game -- matching it exactly is deliberate).
C.SIGNIFICANT = {
	ElementObjective = "objective",
	ElementMissionEnd = "mission_end",
	ElementWaypoint = "waypoint",
	ElementEquipment = "equipment",
	ElementCarry = "carry",
	ElementLootSecuredTrigger = "loot",
	ElementLootPile = "loot",
	ElementAwardAchievment = "achievement",
	ElementExperience = "value",
	ElementMoney = "value",
}

-- Classes that pass execution on through a `_values.elements` list as well as
-- through `on_executed`, without changing anything's enabled state. A counter
-- operator ticks a counter whose own `on_executed` fires when it reaches zero, so
-- the chain is real -- but the counter has to be enabled to run, exactly like any
-- other edge. These are relays only: reaching one proves nothing on its own.
C.VALUE_RELAY_ELEMENTS = {
	ElementCounterOperator = true,
	ElementCounterReset = true,
}

-- The class that ENABLES other elements, which is a different kind of edge and
-- has to be walked differently. `ElementToggle:on_executed` calls set_enabled on
-- its targets (coreelementtoggle.lua:20-33), so those targets are normally
-- DISABLED at the moment we look at them -- gating the walk on their enabled
-- state would stop one hop short of every "interact -> toggle -> objective"
-- chain, which is the single most common shape in the vanilla scripts.
C.TOGGLE_ELEMENT = "ElementToggle"

-- Toggle direction that DISABLES its targets. Following it would count reaching
-- an objective element as significance when the effect is to switch it off.
C.TOGGLE_OFF = "off"

-- The class whose elements own player-facing mission interactions.
C.INTERACTION_ELEMENT = "ElementInteraction"

-- The class that binds a world unit's run sequences to mission logic
-- (coreelementunitsequencetrigger.lua). This is the only generic link between a
-- world-placed prop that carries its own interaction extension -- a safe, a fuse
-- box, a valve -- and the mission script, because `set_mission_element` is only
-- ever called on the dummies ElementInteraction spawns, and only on the host.
C.SEQUENCE_TRIGGER_ELEMENT = "ElementUnitSequenceTrigger"

-- Objective-element states that mean "this objective is being handed to the
-- player" as opposed to being closed out.
C.OBJECTIVE_ACTIVATING_STATES = {
	activate = true,
	complete_and_activate = true,
	remove_and_activate = true,
}

--============================================================================
-- colour palette
--============================================================================
-- The named colours the options menu offers, in menu order. They are chosen to
-- stay distinguishable from the vanilla interactable palette (orange 1/0.5/0) and
-- deployable palette (green 0.1/1/0.5) so a highlighted objective never reads as
-- an ammo bag.
--
-- The menu picks from this list; the settings file can hold any RGB triple, which
-- is why the stored setting is the colour itself rather than an index into here.
C.COLOR_PRESETS = {
	{ id = "yellow", rgb = { 1.0, 0.85, 0.1 } },
	{ id = "cyan", rgb = { 0.15, 0.85, 1.0 } },
	{ id = "violet", rgb = { 0.65, 0.35, 1.0 } },
	{ id = "green", rgb = { 0.35, 1.0, 0.45 } },
	{ id = "red", rgb = { 1.0, 0.35, 0.25 } },
	{ id = "orange", rgb = { 1.0, 0.55, 0.1 } },
	{ id = "white", rgb = { 1.0, 1.0, 1.0 } },
	{ id = "grey", rgb = { 0.45, 0.45, 0.45 } },
}

-- Default palette index per category.
C.DEFAULT_PALETTE = {
	[C.CATEGORY.COLLECTIBLE] = 2,
	[C.CATEGORY.PRIMARY] = 1,
	[C.CATEGORY.SECONDARY] = 3,
	[C.CATEGORY.OPTIONAL] = 4,
	[C.CATEGORY.ESCAPE] = 5,
	[C.CATEGORY.COMPLETED] = 8,
}

-- The RGB triple for a palette index, clamped into range so a corrupt setting
-- yields a colour rather than an error.
function C.palette_rgb(index)
	index = tonumber(index) or 1
	if index < 1 then index = 1 end
	if index > #C.COLOR_PRESETS then index = #C.COLOR_PRESETS end
	local rgb = C.COLOR_PRESETS[index].rgb
	return { rgb[1], rgb[2], rgb[3] }
end

--============================================================================
-- contour presets
--============================================================================
-- Preset names registered into ContourExt._types. They are prefixed so they can
-- never collide with a vanilla or third-party preset name.
--
-- IMPORTANT: these are added to ContourExt._types but deliberately NOT to
-- ContourExt.indexed_types. That array is the wire format for the vanilla
-- `sync_contour_add` / `sync_contour_remove` messages (it is indexed by
-- position), so appending to it would shift every index and desync contour
-- traffic with unmodded peers. Because this mod always adds contours with
-- sync = false, the index is never looked up and leaving the array untouched is
-- both safe and required. See present/contour.lua.
C.CONTOUR_PREFIX = "oih_"

C.CONTOUR_PRESET = {}
for _, category in ipairs(C.CATEGORY_ORDER) do
	C.CONTOUR_PRESET[category] = C.CONTOUR_PREFIX .. category
end

-- ContourExt applies ONLY the preset at index 1 of a unit's list, and inserts a
-- new setup after every entry whose priority is <= its own -- so a LOWER number
-- wins and a TIE loses (contourext.lua:332-346, and `_upd_color` reads
-- `_contour_list[1]` at :709-716).
--
-- Vanilla's lowest priority is 1 (deployable_selected, generic_interactable_selected,
-- hostage_trade, medic_heal, ...), so anything above 0 can land at index 2 behind a
-- preset the unit already carries and then draw nothing at all -- while `add` still
-- returns a setup and reports success. 0 is the only value that is guaranteed to be
-- applied.
--
-- Taking the top slot is correct here: the mod is only ever asked to colour a unit
-- the mission has made an objective target, and that is the more important thing to
-- show. Vanilla's own preset is restored on release, because removing index 1 makes
-- ContourExt re-apply the next one down (contourext.lua:561-566).
C.CONTOUR_PRIORITY = 0

--============================================================================
-- HUD marker
--============================================================================
-- Waypoint ids are namespaced so remove_waypoint can never touch a mission's own
-- waypoint, and so a leaked marker is identifiable in a HUD dump.
C.WAYPOINT_PREFIX = "oih_wp_"

-- Vanilla icon used for markers. `wp_standard` is the base game's generic
-- objective waypoint and is guaranteed present in tweak_data.hud_icons.
C.WAYPOINT_ICON = "wp_standard"

--============================================================================
-- tuning
--============================================================================
C.TUNING = {
	-- Reachability walk bounds. Mission scripts are wide but shallow; 12 hops
	-- covers every real "interact -> ... -> objective" chain observed in the
	-- vanilla scripts, and the visit cap makes a pathological script cheap
	-- rather than fatal.
	max_walk_depth = 12,
	max_walk_visits = 400,

	-- Position quantisation (cm) for the element-position index. ElementInteraction
	-- spawns its dummy at exactly `_values.position`, so this only absorbs float
	-- representation noise -- it is not a proximity search.
	position_grid = 10,

	-- Hard ceiling on tracked targets. Reaching it means the classifier has gone
	-- wrong somewhere; the cap keeps that a visual annoyance rather than a stall.
	max_targets = 256,

	-- A world unit can be referenced by several sequence triggers. Their analyses
	-- are merged, so this only bounds the work, not the answer.
	max_elements_per_unit = 8,
}

--============================================================================
-- diagnostics
--============================================================================
-- Reasons a candidate was rejected, reported by the visibility policy. Kept as
-- constants so the debug log and the tests agree on spelling.
C.REJECT = {
	DISABLED = "mod_disabled",
	CATEGORY_OFF = "category_disabled",
	NOT_EXPOSED = "not_exposed",
	COMPLETED = "completed_hidden",
	NO_CATEGORY = "unclassified",
	BODY_BAG = "body_bag_hidden",
	DROPPED_BAG = "dropped_bag_hidden",
}

--============================================================================
-- carry classification
--============================================================================
-- The carry type vanilla gives bodies and hostages
-- (`tweak_data.carry.person.type` and `special_person.type`, carrytweakdata.lua:184
-- and :194). Reading the type rather than the carry id keeps this generic: any
-- DLC that adds another body-like carryable declares the same type.
C.CARRY_TYPE_BEING = "being"

return C
