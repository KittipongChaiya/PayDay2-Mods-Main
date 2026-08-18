-- Objective Intelligence Highlight :: outline presentation
--
-- Draws through the base game's own ContourExt rather than around it. Three
-- details make that safe, and all three are load-bearing:
--
-- 1. PRESETS ARE ADDED TO `_types` BUT NOT TO `indexed_types`.
--    `ContourExt.indexed_types` is a sorted array whose *positions* are the wire
--    format for the vanilla `sync_contour_add` / `sync_contour_remove` messages
--    (contourext.lua builds it at load and reads it with `table.index_of` when
--    syncing). Appending to it would shift every index and desync contour traffic
--    with unmodded peers. This mod always adds contours with `sync = false`, so
--    the index is never consulted and leaving the array alone is both safe and
--    required.
--
-- 2. THE PRESETS ARE INERT.
--    No `fadeout`, no `flash`, no `ray_check`, so `ContourExt:_chk_update_state`
--    leaves the unit's contour update disabled -- a highlight costs zero per-frame
--    work. No `material_swap_required`, so no unit needs a `base` extension it may
--    not have. No `trigger_marked_event`, so no mission `marked`/`unmarked` event
--    fires and nothing achievement-related is touched. And because
--    `ContourExt:save` only persists setups that are both synced and
--    element-owned, ours never enter a savegame.
--
-- 3. THE INTERACTION'S DIRECT MATERIAL WRITES ARE SUSPENDED WHILE WE OWN A UNIT.
--    `BaseInteractionExt:set_contour` writes `contour_color`/`contour_opacity`
--    straight onto the materials on select, unselect and activation, which would
--    overwrite whatever ContourExt put there. The base game ships
--    `set_contour_override(state)` for exactly this and never calls it itself, so
--    setting it is a zero-conflict way to take ownership -- and clearing it plus
--    one `set_contour("standard_color")` puts the unit back exactly as it was.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log
local Guard = OIH.guard
local Config = OIH.config
local Palette = OIH.palette

OIH.contour = OIH.contour or {}
local Contour = OIH.contour

Contour._registered = false
-- unit key -> { unit, preset, setup, had_override, selected, contourable }
Contour._owned = Contour._owned or {}

--============================================================================
-- preset registration
--============================================================================

-- Install our presets into ContourExt._types. Idempotent, and a no-op when
-- ContourExt is not loaded (menu state, headless).
function Contour.register_presets()
	if Contour._registered then return true end

	local ext = rawget(_G, "ContourExt")
	if type(ext) ~= "table" or type(ext._types) ~= "table" then return false end

	local indexed_before = type(ext.indexed_types) == "table" and #ext.indexed_types or 0

	for _, category in ipairs(C.CATEGORY_ORDER) do
		local name = C.CONTOUR_PRESET[category]
		if not ext._types[name] then
			ext._types[name] = {
				priority = C.CONTOUR_PRIORITY,
				-- Colour is always supplied per-add as an override, so the preset
				-- itself deliberately carries none: a preset colour would be a
				-- second source of truth that could drift from the configuration.
			}
		end
	end

	-- Defensive: if some other mod rebuilt indexed_types after we touched _types,
	-- our names would have entered the wire format. Say so loudly rather than
	-- silently desyncing.
	local indexed_after = type(ext.indexed_types) == "table" and #ext.indexed_types or 0
	if indexed_after ~= indexed_before then
		Log:error("ContourExt.indexed_types changed size during preset registration " ..
			"(%d -> %d); contour sync may be unsafe", indexed_before, indexed_after)
	end

	Contour._registered = true
	Log:info("registered %d contour presets", #C.CATEGORY_ORDER)
	return true
end

--============================================================================
-- renderability
--============================================================================

-- Idstring hashes the string every call, which is why the base game hoists these
-- to file scope (contourext.lua:8-11, interactionext.lua:46). They cannot be built
-- at load time here because the mod also loads in the menu state and headlessly,
-- so they are memoised on first use instead.
local ids_material, ids_contour_color

local function contour_idstrings()
	if ids_material then return ids_material, ids_contour_color end
	local idstring = rawget(_G, "Idstring")
	if type(idstring) ~= "function" then return nil end
	ids_material = idstring("material")
	ids_contour_color = idstring("contour_color")
	return ids_material, ids_contour_color
end

-- True when an outline would actually be visible on this unit: it needs a
-- contour extension and at least one material carrying the `contour_color`
-- variable. Mission `interaction_dummy` units have neither, which is why they get
-- a HUD marker instead.
--
-- Only positive answers are cached, and the cache is keyed on the unit rather
-- than on ownership, so a unit that is probed repeatedly before it is ever
-- highlighted is scanned once instead of on every evaluation. Negatives stay
-- uncached deliberately: a unit can gain materials after spawning, and caching
-- "no" would permanently mislabel one that was merely not ready yet.
Contour._contourable = Contour._contourable or {}

function Contour.can_contour(unit)
	if not Guard.is_alive(unit) then return false end

	local key = Contour.key_of(unit)
	if key and Contour._contourable[key] then return true end

	if not Guard.ext(unit, "contour") then return false end

	local material_id, color_id = contour_idstrings()
	if not material_id then return false end

	local ok, materials = Guard.invoke(unit, "get_objects_by_type", material_id)
	if not ok or type(materials) ~= "table" then return false end

	for _, material in ipairs(materials) do
		local has_ok, has = Guard.invoke(material, "variable_exists", color_id)
		if has_ok and has then
			if key then Contour._contourable[key] = true end
			return true
		end
	end

	return false
end

-- Stable, sortable identity for a unit. `unit:key()` is userdata in-engine, which
-- cannot be compared with `<`, so everything downstream keys on the string form.
function Contour.key_of(unit)
	local ok, key = Guard.invoke(unit, "key")
	if not ok or key == nil then return nil end
	return tostring(key)
end

--============================================================================
-- apply / release
--============================================================================

local function take_override(unit, state)
	local interaction = Guard.ext(unit, "interaction")
	if not interaction then return nil end

	-- Remember what it was so a third party that had already set it keeps its
	-- setting when we let go.
	local had = interaction._contour_override and true or false
	Guard.invoke(interaction, "set_contour_override", true)
	state.had_override = had
	return true
end

local function give_back_override(unit, state)
	local interaction = Guard.ext(unit, "interaction")
	if not interaction then return end
	Guard.invoke(interaction, "set_contour_override", state.had_override or false)
	-- Put the vanilla colour and opacity back the way set_active/unselect would
	-- have left them. Without this the unit keeps our colour until something else
	-- happens to touch it.
	Guard.invoke(interaction, "set_contour", "standard_color")
end

-- Highlight `unit` in `category`. Re-applying with a different category recolours
-- in place rather than removing and re-adding, which avoids a one-frame flicker.
function Contour.apply(unit, category)
	if not Guard.is_alive(unit) then return false end

	local preset = Palette.preset(category)
	if not preset then return false end

	local ext = Guard.ext(unit, "contour")
	if not ext then return false end

	local key = Contour.key_of(unit)
	if not key then return false end

	local color = Palette.vector(category)
	local state = Contour._owned[key]

	if state and state.preset == preset then
		state.category = category
		if not state.selected then
			Guard.invoke(ext, "change_color", preset, color)
		end
		return true
	end

	if state then
		-- Category changed: drop the old preset before adding the new one, so a
		-- unit never carries two of ours at once.
		Guard.invoke(ext, "remove", state.preset, false, false)
		state.preset = preset
		state.category = category
	else
		state = { unit = unit, preset = preset, category = category }
		Contour._owned[key] = state
		take_override(unit, state)
	end

	-- sync = false is not an optimisation, it is the contract: see the header.
	local ok, setup = Guard.invoke(ext, "add", preset, false, nil, color)
	if not ok then
		-- Hand the override back before forgetting the unit. Dropping the record
		-- while `_contour_override` is still true would suppress
		-- `BaseInteractionExt:set_contour` (interactionext.lua:725) for the rest of
		-- the heist, and no later release could undo it.
		give_back_override(unit, state)
		Contour._owned[key] = nil
		return false
	end
	state.setup = setup

	if state.selected then Contour._paint_selected(unit, state, true) end
	return true
end

function Contour.release(unit)
	local key = Contour.key_of(unit)
	if not key then return false end
	return Contour.release_key(key)
end

-- Release by key, for the case where the unit has already been destroyed and
-- `unit:key()` is no longer callable.
function Contour.release_key(key)
	local state = Contour._owned[key]
	if not state then return false end
	Contour._owned[key] = nil

	local unit = state.unit
	if Guard.is_alive(unit) then
		local ext = Guard.ext(unit, "contour")
		if ext then Guard.invoke(ext, "remove", state.preset, false, false) end
		give_back_override(unit, state)
	end
	return true
end

function Contour.release_all()
	local n = 0
	for key in pairs(Contour._owned) do
		if Contour.release_key(key) then n = n + 1 end
	end
	Contour._owned = {}
	-- Unit keys are only unique within a session, so the renderability cache is
	-- dropped with the rest of the heist state.
	Contour._contourable = {}
	return n
end

function Contour.owns(unit)
	local key = Contour.key_of(unit)
	return key ~= nil and Contour._owned[key] ~= nil
end

function Contour.count()
	local n = 0
	for _ in pairs(Contour._owned) do n = n + 1 end
	return n
end

--============================================================================
-- selection feedback
--============================================================================

function Contour._paint_selected(unit, state, is_selected)
	local ext = Guard.ext(unit, "contour")
	if not ext then return end
	local color = is_selected and Palette.selected_vector() or Palette.vector(state.category)
	Guard.invoke(ext, "change_color", state.preset, color)
end

-- Called from the selected/unselect hooks. Because we hold the interaction's
-- contour override, vanilla can no longer flash the unit white when the player
-- looks at it -- so we reproduce that ourselves, using the base game's own
-- selected colour. Switched off, a highlighted target simply keeps its category
-- colour while targeted.
--
-- `state.selected` is only ever true while the feature is ON. It gates two other
-- places (the recolour fast path and the re-add in `apply`), so letting it track
-- aim while the feature is off would suppress colour changes and paint the
-- selection white anyway -- which is what "off" is supposed to prevent.
function Contour.set_selected(unit, is_selected)
	local key = Contour.key_of(unit)
	local state = key and Contour._owned[key]
	if not state then return false end

	if not Config:get("preserve_selection_color") then
		if state.selected then
			-- The setting was turned off mid-aim; clear the white we already put on.
			state.selected = false
			Contour._paint_selected(unit, state, false)
		end
		return false
	end

	state.selected = is_selected and true or false
	Contour._paint_selected(unit, state, state.selected)
	return true
end

return Contour
