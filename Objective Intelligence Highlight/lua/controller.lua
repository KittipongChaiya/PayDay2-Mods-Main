-- Objective Intelligence Highlight :: orchestration
--
-- Owns the set of live interactables, turns it into candidates, and drives the
-- registry and presenter. This is the only module that knows about all the
-- others, and it is deliberately the only one with a per-frame entry point.
--
-- There is no polling. `update` does two things per frame: drain the event queue
-- (a table length check when nothing happened) and, if something marked the state
-- dirty, run one evaluation. Every dirty mark comes from a vanilla call the game
-- was going to make anyway -- an interactable registering, an interaction being
-- activated, an objective changing, a mission element being toggled.
--
-- The membership set is maintained from ObjectInteractionManager's own add/remove
-- calls rather than by reading its private list every frame. That list is the
-- authoritative set of ACTIVE interactables, and on a client it is kept correct by
-- the vanilla `interaction_set_active` network message -- which is why this mod
-- needs no networking of its own and is correct for host and client alike.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log
local Guard = OIH.guard
local Config = OIH.config
local Events = OIH.events
local Graph = OIH.graph
local Reach = OIH.reachability
local State = OIH.mission_state
local Roles = OIH.classify_interaction
local Categories = OIH.classify_category
local Visibility = OIH.visibility
local Adapters = OIH.adapters
local Registry = OIH.registry
local Contour = OIH.contour
local Presenter = OIH.presenter

OIH.controller = OIH.controller or {}
local Controller = OIH.controller

Controller._units = Controller._units or {}
Controller._completed = Controller._completed or {}
Controller._dirty = false
Controller._active = false
Controller._graph_pending = false
Controller._evaluations = 0

--============================================================================
-- lifecycle
--============================================================================

function Controller:reset()
	Presenter.clear()
	Registry:reset()
	Graph:clear()
	Reach:clear_cache()
	State:reset()
	Events:clear()
	Guard.reset_reports()

	self._units = {}
	self._completed = {}
	self._dirty = false
	self._active = false
	self._graph_pending = false
	self._element_state_dirty = false
end

-- A mission element was enabled or disabled. Bumping the graph generation here
-- would throw away every memoised reachability answer, and during level load that
-- happens hundreds of times -- so the invalidation is deferred and coalesced into
-- the next evaluation, which needs to run anyway.
--
-- An id we have never seen also means the index is stale. Mission scripts create
-- whole element sets at runtime for dynamically-placed instances
-- (MissionScript:external_create_instance_elements, coremissionmanager.lua:438),
-- and without this the graph would stay a one-shot snapshot taken on the first
-- frame and everything inside such an instance would be invisible for the heist.
function Controller:note_element_state_changed(element_id)
	self._element_state_dirty = true

	if element_id ~= nil and Graph:is_built() and not Graph:node(element_id) then
		self._graph_pending = true
		Log:debug("element %s is not in the index; re-indexing the mission scripts",
			tostring(element_id))
	end

	self:mark_dirty("mission element toggled")
end

-- Called once a heist is running. Idempotent: several vanilla entry points can
-- reasonably be the first to notice, and all of them route here.
function Controller:start()
	if self._active then return end
	self._active = true
	self._graph_pending = true

	Contour.register_presets()
	self:seed_from_interaction_manager()
	self:mark_dirty("heist start")

	Log:info("active (%d interactable(s) already registered)", self:unit_count())
end

function Controller:stop()
	if not self._active then return end
	Log:info("standing down after %d evaluation(s)", self._evaluations)
	self:reset()
end

function Controller:is_active()
	return self._active
end

-- Pick up interactables that registered before our hooks were installed. Reading
-- ObjectInteractionManager's list once at start is worth the private-field access;
-- from then on membership is maintained purely from its add/remove calls.
function Controller:seed_from_interaction_manager()
	local manager = Guard.manager("interaction")
	if not manager then return 0 end

	local units = rawget(manager, "_interactive_units")
	if type(units) ~= "table" then return 0 end

	local n = 0
	for _, unit in ipairs(units) do
		if self:note_unit_added(unit) then n = n + 1 end
	end
	return n
end

--============================================================================
-- membership
--============================================================================

function Controller:note_unit_added(unit)
	if not Guard.is_alive(unit) then return false end
	local key = Contour.key_of(unit)
	if not key or self._units[key] then return false end
	self._units[key] = unit

	-- An interactable coming back is live again, not finished. Mission phases
	-- routinely deactivate and re-activate the same door, computer or valve
	-- (ElementInteraction:set_enabled -> interaction:set_active -> the manager's
	-- remove_unit / add_unit pair), and without this the first deactivation would
	-- flag it COMPLETED for the rest of the heist and hide it permanently.
	self._completed[key] = nil

	self:mark_dirty("interactable added")
	return true
end

function Controller:note_unit_removed(unit)
	local key = Contour.key_of(unit)
	if not key or not self._units[key] then return false end

	-- An interactable leaving the manager's list means it was deactivated. If we
	-- were tracking it, the player just finished with it -- which is what
	-- "completed" means for a target, and the only generic way to know.
	if Registry:get(key) then
		self._completed[key] = true
	end

	self._units[key] = nil
	self:mark_dirty("interactable removed")
	return true
end

function Controller:unit_count()
	local n = 0
	for _ in pairs(self._units) do n = n + 1 end
	return n
end

--============================================================================
-- scheduling
--============================================================================

function Controller:mark_dirty(reason)
	if not self._dirty then
		self._dirty = true
		Log:trace("re-evaluation queued: %s", tostring(reason))
	end
end

-- Per-frame entry point, called from the GameSetup update hook. Two cheap checks
-- when there is nothing to do.
function Controller:update()
	if not self._active then return end

	Events:drain()

	if self._graph_pending then
		Guard.call("controller.build_graph", function() self:try_build_graph() end)
	end

	if self._dirty then
		self._dirty = false
		Guard.call("controller.evaluate", function() self:evaluate() end)
	end
end

-- The mission scripts are parsed during level load, so the first frames of a
-- heist may run before they exist. Retry until they do, then stop asking.
function Controller:try_build_graph()
	local manager = Guard.manager("mission")
	if not manager then return false end

	local ok, scripts = Guard.invoke(manager, "scripts")
	if not ok or type(scripts) ~= "table" or next(scripts) == nil then return false end

	self._graph_pending = false
	Graph:build(scripts)
	Reach:clear_cache()
	self:mark_dirty("mission graph built")
	return true
end

--============================================================================
-- world access
--============================================================================

-- Everything the evaluation needs from the live game, behind one injectable
-- table so the whole decision pass is testable headlessly.
function Controller:world()
	local units = {}
	for key, unit in pairs(self._units) do
		if Guard.is_alive(unit) then
			units[#units + 1] = { key = key, unit = unit }
		else
			self._units[key] = nil
		end
	end

	return {
		units = units,
		player_position = function()
			local player = Guard.manager("player")
			if not player then return nil end
			local ok, unit = Guard.invoke(player, "player_unit")
			if not ok or not Guard.is_alive(unit) then return nil end
			local pos_ok, position = Guard.invoke(unit, "position")
			return pos_ok and position or nil
		end,
	}
end

--============================================================================
-- candidate assembly
--============================================================================

-- The editor id a mission script addresses a world unit by. Mirrors
-- MissionManager:runned_unit_sequence, which reads `unit_data().unit_id` and falls
-- back to `editor_id()` when it is 0 (coremissionmanager.lua:209-213).
local function editor_unit_id(unit)
	local unit_data = Guard.ext(unit, "unit_data")
	local id = type(unit_data) == "table" and unit_data.unit_id or nil
	if id ~= nil and id ~= 0 then return id end

	local ok, editor_id = Guard.invoke(unit, "editor_id")
	if ok and editor_id ~= nil and editor_id ~= 0 then return editor_id end
	return nil
end

-- Map a live interactable back to the mission element(s) that describe what
-- interacting with it achieves. Three paths, in decreasing precision, and all
-- three are exact lookups -- none is a proximity search:
--
--   1. The host's direct link. `MissionElementInteractionExt:set_mission_element`
--      (interactionext.lua:2786) is called by ElementInteraction:init, and only
--      `if Network:is_server()` (elementinteraction.lua:8).
--
--   2. Exact spawn position. A client has the same network-synced dummy with no
--      link at all, and the host spawned it at `_values.position`.
--
--   3. Sequence triggers on the unit's editor id. This is the only path that
--      reaches a world-placed prop carrying its own interaction extension -- a
--      safe, a fuse box, a valve, a door -- because such a prop never has a
--      mission element attached and no ElementInteraction sits at its position.
--      Without it those props resolve to nothing and can never be classified as
--      objective targets, which is most of the feature.
--
-- Returns an array of node ids (usually one), bounded by max_elements_per_unit.
function Controller:resolve_elements(unit, interaction)
	local element = rawget(interaction, "_mission_element")
	if type(element) == "table" and element._id ~= nil then
		local node = Graph:node(element._id)
		if node then return { node.id } end
	end

	local ok, position = Guard.invoke(unit, "position")
	if ok and position ~= nil then
		local node = Graph:node_at_position(position)
		if node then return { node.id } end
	end

	local triggers = Graph:sequence_triggers_for_unit(editor_unit_id(unit))
	if #triggers == 0 then return nil end

	local ids = {}
	for _, node in ipairs(triggers) do
		if #ids >= C.TUNING.max_elements_per_unit then break end
		ids[#ids + 1] = node.id
	end
	return ids
end

-- What kind of carryable this unit is, if it is one at all. Three facts, each
-- read from the field the engine itself uses:
--
--   carry_id -- `CarryInteractionExt` reads this to decide whether the player can
--               take the bag (interactionext.lua:2225), so it is the engine's own
--               answer to "is this loot".
--   is_being -- `tweak_data.carry[id].type == "being"` is what vanilla gives
--               bodies and hostages (carrytweakdata.lua:184, :194).
--   dropped  -- `latest_peer_id` is set ONLY by `PlayerManager:sync_carry_data`
--               (playermanager.lua:5337), which runs only on the drop path. Its
--               presence therefore means a player threw this bag down.
local function carry_info(unit)
	local carry_data = Guard.ext(unit, "carry_data")
	if not carry_data then return nil end

	local ok, carry_id = Guard.invoke(carry_data, "carry_id")
	if not ok or type(carry_id) ~= "string" or carry_id == "" then return nil end

	local _, peer_id = Guard.invoke(carry_data, "latest_peer_id")

	local carry_type
	local tweak_data = rawget(_G, "tweak_data")
	local carry_tweaks = type(tweak_data) == "table" and tweak_data.carry or nil
	local entry = type(carry_tweaks) == "table" and carry_tweaks[carry_id] or nil
	if type(entry) == "table" then carry_type = entry.type end

	return {
		carry_id = carry_id,
		is_being = carry_type == C.CARRY_TYPE_BEING,
		dropped = peer_id ~= nil,
	}
end

local function interaction_tweak(interaction)
	local tweak = rawget(interaction, "_tweak_data")
	if type(tweak) == "table" then return tweak end

	local id = rawget(interaction, "tweak_data")
	local tweak_data = rawget(_G, "tweak_data")
	if id and type(tweak_data) == "table" and type(tweak_data.interaction) == "table" then
		local entry = tweak_data.interaction[id]
		if type(entry) == "table" then return entry end
	end
	return nil
end

local function distance_between(a, b)
	if a == nil or b == nil then return nil end
	local ok, value = pcall(function()
		local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
		return math.sqrt(dx * dx + dy * dy + dz * dz)
	end)
	return ok and value or nil
end

-- Build the candidate record for one interactable, or nil when it is not one of
-- ours. `nil` is a first-class answer: an interaction the generic rules cannot
-- place is left alone rather than guessed at.
--
-- Returns `candidate, diagnosis`. `diagnosis` is filled in only when there is no
-- candidate, and exists so the diagnostic report can say WHY without maintaining
-- a second copy of this logic -- the duplicate it replaced had drifted from this
-- one on three separate axes.
function Controller:build_candidate(entry, require_enabled_chain)
	local unit, key = entry.unit, entry.key

	local interaction = Guard.ext(unit, "interaction")
	if not interaction then return nil, nil end

	local active_ok, is_active = Guard.invoke(interaction, "active")
	local disabled_ok, is_disabled = Guard.invoke(interaction, "disabled")
	local exposed = (active_ok and is_active and true or false)
		and not (disabled_ok and is_disabled)

	local completed = self._completed[key] and true or false

	-- Cheapest possible exit for the overwhelmingly common case: an interactable
	-- the mission has not made live and the player has not asked to see.
	if not exposed and not completed and not Config:get("reveal_unexposed") then
		return nil, nil
	end

	local element_ids = self:resolve_elements(unit, interaction)
	local analysis = element_ids and Reach:analyse_many(element_ids, require_enabled_chain) or nil
	local kinds = analysis and analysis.kinds or nil

	local tweak = interaction_tweak(interaction)
	local carry = carry_info(unit)
	local is_pickup = Roles.is_pickup({
		carry_id = carry and carry.carry_id or nil,
		grants_equipment = rawget(interaction, "_special_equipment"),
		tweak = tweak,
		kinds = kinds,
	})

	local category = Categories.resolve({
		is_pickup = is_pickup,
		kinds = kinds,
		objectives = analysis and analysis.objectives or nil,
		is_active = function(id) return State:is_active(id) end,
		completed = completed,
	})

	if not category then
		return nil, {
			tweak = rawget(interaction, "tweak_data"),
			element_id = element_ids and element_ids[1] or nil,
			element_count = element_ids and #element_ids or 0,
			reason = not element_ids and "no mission element resolved"
				or (analysis.truncated and "analysis truncated" or "no significant chain"),
		}
	end

	local pos_ok, position = Guard.invoke(unit, "position")
	if not pos_ok then position = nil end

	return {
		key = key,
		unit = unit,
		category = category,
		exposed = exposed or completed,
		completed = completed,
		is_body_bag = carry and carry.is_being or false,
		is_dropped_bag = carry and carry.dropped or false,
		element_id = element_ids and element_ids[1] or nil,
		position = position,
		pos_key = position and Graph.position_key(position) or nil,
		render = Presenter.render_path(unit),
	}, nil
end

--============================================================================
-- evaluation
--============================================================================

-- One full pass: assemble candidates, let adapters refine them, apply the
-- visibility policy, cap markers, then diff and present.
--
-- Adapters run BEFORE the visibility policy on purpose -- that ordering is what
-- makes "an adapter cannot reveal an unexposed objective" a property of the
-- pipeline rather than a rule adapter authors have to remember.
function Controller:evaluate(injected_world)
	self._evaluations = self._evaluations + 1

	if self._element_state_dirty then
		self._element_state_dirty = false
		Graph:bump_generation()
	end

	if not Config:get("enabled") then
		Presenter.apply(Registry:clear())
		return 0
	end

	local world = injected_world or self:world()
	local require_enabled_chain = Visibility.require_enabled_chain()

	local candidates = {}
	for _, entry in ipairs(world.units) do
		local candidate = self:build_candidate(entry, require_enabled_chain)
		if candidate then candidates[candidate.key] = candidate end
	end

	candidates = Adapters.refine(candidates, {
		graph = Graph,
		mission_state = State,
		active_objectives = State:active_ids(),
		candidate_count = self:unit_count(),
	}) or {}

	local player_position = world.player_position and world.player_position() or nil

	local desired = {}
	for key, candidate in pairs(candidates) do
		local visible = Visibility.evaluate(candidate)
		if visible then
			candidate.distance = distance_between(player_position, candidate.position)
			desired[key] = candidate
		end
	end

	Presenter.apply(Registry:apply(Presenter.limit_markers(desired)))

	-- Resolved at call time: selftest loads after this module, and the report is
	-- an opt-in diagnostic that must never be on the critical path.
	if Config:get("debug_report") and OIH.selftest then
		Guard.call("controller.debug_report", OIH.selftest.maybe_log_unresolved)
	end

	return Registry:count()
end

function Controller:stats()
	return {
		active = self._active,
		units = self:unit_count(),
		targets = Registry:count(),
		evaluations = self._evaluations,
		graph = Graph:stats(),
		reachability = Reach:stats(),
		presentation = Presenter.stats(),
		adapters = Adapters.count(),
	}
end

return Controller
