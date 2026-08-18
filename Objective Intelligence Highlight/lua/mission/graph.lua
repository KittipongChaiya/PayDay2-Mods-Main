-- Objective Intelligence Highlight :: mission-script index
--
-- Turns the live mission scripts into a read-only graph the rest of the mod can
-- query cheaply. Nothing here interprets meaning -- it only makes the data
-- addressable:
--
--   id        -> node (class, values, owning script, live element)
--   id        -> successor ids  (what executing this element runs next)
--   class     -> nodes of that class
--   position  -> the ElementInteraction that spawns a dummy there
--   unit id   -> elements that reference that world unit
--
-- The whole module is pure: `build` takes whatever `managers.mission:scripts()`
-- returns and touches nothing else, so the suite feeds it synthetic scripts.
--
-- Both host and client parse the same mission files, so this index exists and
-- agrees on both. What differs is ownership: ElementInteraction only spawns its
-- dummy unit `if Network:is_server()`, and only the host gets
-- `interaction():set_mission_element(...)`. The position index is what lets a
-- client map that same dummy back to its element -- the host spawns it at
-- exactly `_values.position`, so the mapping is exact rather than a proximity
-- guess.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log

OIH.graph = OIH.graph or {}
local Graph = OIH.graph

local GRID = C.TUNING.position_grid

Graph._built = false
Graph._generation = 0
Graph._nodes = {}
Graph._by_class = {}
Graph._by_position = {}
Graph._by_unit_id = {}
Graph._script_of = {}

--============================================================================
-- helpers
--============================================================================

-- Quantised position key. ElementInteraction spawns its dummy at exactly
-- `_values.position`, so this only absorbs float representation noise; it is not
-- a radius search and must never be widened into one.
local function position_key(position)
	if type(position) ~= "table" and type(position) ~= "userdata" then return nil end
	local ok, x, y, z = pcall(function() return position.x, position.y, position.z end)
	if not ok or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
		return nil
	end
	return string.format("%d/%d/%d",
		math.floor(x / GRID + 0.5),
		math.floor(y / GRID + 0.5),
		math.floor(z / GRID + 0.5))
end

Graph.position_key = position_key

--============================================================================
-- build
--============================================================================

-- Index sequence triggers by the world unit they watch.
--
-- ElementUnitSequenceTrigger normalises `_values.unit_id` + `_values.sequence`
-- into `_values.sequence_list` in its constructor
-- (coreelementunitsequencetrigger.lua:9-17), which has already run by the time
-- the scripts reach us -- but both shapes are read, because the constructor only
-- fills it in when `sequence_list` was absent.
--
-- Only this one class is indexed. ElementEnableUnit and friends also name units,
-- but "the mission can enable this prop" says nothing about what interacting with
-- it achieves, whereas a sequence trigger is precisely "this unit did something,
-- now run mission logic".
local function index_sequence_units(self, node)
	if node.class ~= C.SEQUENCE_TRIGGER_ELEMENT then return end

	local function add(unit_id)
		if unit_id == nil then return end
		self._by_unit_id[unit_id] = self._by_unit_id[unit_id] or {}
		table.insert(self._by_unit_id[unit_id], node)
	end

	local list = node.values.sequence_list
	if type(list) == "table" then
		for _, entry in ipairs(list) do
			if type(entry) == "table" then add(entry.unit_id) end
		end
	end
	add(node.values.unit_id)
end

local function index_position(self, node)
	if node.class ~= C.INTERACTION_ELEMENT then return end
	local key = position_key(node.values.position)
	if not key then return end
	-- A multi-map: two interaction elements at one point is legal (a mission can
	-- stack two prompts on one prop), and an ambiguous key must degrade to
	-- "cannot resolve" rather than silently picking one.
	self._by_position[key] = self._by_position[key] or {}
	table.insert(self._by_position[key], node)
end

-- Build the index from a `name -> MissionScript` map. Rebuilding replaces the
-- previous contents wholesale and bumps the generation, which invalidates every
-- memoised reachability answer.
function Graph:build(scripts)
	self:clear()

	if type(scripts) ~= "table" then
		Log:warn("mission graph: no scripts to index")
		return false
	end

	local n_elements, n_scripts = 0, 0

	for script_name, script in pairs(scripts) do
		local elements = type(script) == "table" and script._elements
		local groups = type(script) == "table" and script._element_groups

		if type(elements) == "table" and type(groups) == "table" then
			n_scripts = n_scripts + 1

			-- The class name is only recorded on `_element_groups`, so the class
			-- of an element is recovered by walking the groups rather than by
			-- asking the element (which does not keep it).
			local class_of = {}
			for class_name, members in pairs(groups) do
				for _, element in ipairs(members) do
					local id = element._id
					if id ~= nil then class_of[id] = class_name end
				end
			end

			for id, element in pairs(elements) do
				local values = element._values
				if type(values) == "table" then
					local node = {
						id = id,
						class = class_of[id] or "Unknown",
						values = values,
						element = element,
						script = script_name,
					}
					self._nodes[id] = node
					self._script_of[id] = script_name
					self._by_class[node.class] = self._by_class[node.class] or {}
					table.insert(self._by_class[node.class], node)
					index_position(self, node)
					index_sequence_units(self, node)
					n_elements = n_elements + 1
				end
			end
		end
	end

	self._built = n_elements > 0
	self._generation = self._generation + 1

	Log:info("mission graph indexed %d elements across %d scripts (generation %d)",
		n_elements, n_scripts, self._generation)

	return self._built
end

function Graph:clear()
	self._built = false
	self._nodes = {}
	self._by_class = {}
	self._by_position = {}
	self._by_unit_id = {}
	self._script_of = {}
end

function Graph:is_built()
	return self._built
end

--============================================================================
-- generation
--============================================================================
-- Anything that memoises a graph-derived answer keys it on this number. It is
-- bumped by a rebuild and by any change to element enabled state, because
-- reachability is evaluated through enabled elements only.

function Graph:generation()
	return self._generation
end

function Graph:bump_generation()
	self._generation = self._generation + 1
	return self._generation
end

--============================================================================
-- queries
--============================================================================

function Graph:node(id)
	return self._nodes[id]
end

function Graph:class_of(id)
	local node = self._nodes[id]
	return node and node.class or nil
end

-- Element enabled state. A disabled element is one the mission has not (or no
-- longer) exposed, and traversal stops there -- that is the mechanism by which
-- future objectives stay dark.
function Graph:enabled(id)
	local node = self._nodes[id]
	if not node then return false end
	return node.values.enabled and true or false
end

local function collect(node, include_values_elements)
	local out, seen = {}, {}
	local function push(target)
		if target == nil or seen[target] then return end
		seen[target] = true
		out[#out + 1] = target
	end

	local on_executed = node.values.on_executed
	if type(on_executed) == "table" then
		for _, params in ipairs(on_executed) do
			if type(params) == "table" then push(params.id) end
		end
	end

	if include_values_elements then
		local relayed = node.values.elements
		if type(relayed) == "table" then
			for _, target in ipairs(relayed) do push(target) end
		end
	end

	return out
end

-- Ids this element EXECUTES. `on_executed` is the real execution edge; the value
-- relay classes additionally pass control through `_values.elements`. Everything
-- here has to be enabled to run, so the walk gates these normally.
function Graph:successors(id)
	local node = self._nodes[id]
	if not node then return {} end
	return collect(node, C.VALUE_RELAY_ELEMENTS[node.class] and true or false)
end

-- Ids this element ENABLES -- a different kind of edge, and the reason the walk
-- needs two.
--
-- `ElementToggle:on_executed` calls `set_enabled(true)` on its targets, which are
-- therefore normally disabled when we look at them. Gating this edge on the
-- target's enabled state would break every "interact -> toggle -> objective"
-- chain. The anti-spoiler property is preserved by the TOGGLE'S OWN enabled state:
-- a toggle the mission has not exposed is never traversed into in the first place.
--
-- A toggle pointing "off" is deliberately not followed: its effect is to disable
-- its targets, so counting them as significance would be a false positive.
function Graph:enables(id)
	local node = self._nodes[id]
	if not node or node.class ~= C.TOGGLE_ELEMENT then return {} end
	if node.values.toggle == C.TOGGLE_OFF then return {} end

	local out, seen = {}, {}
	local targets = node.values.elements
	if type(targets) == "table" then
		for _, target in ipairs(targets) do
			if target ~= nil and not seen[target] then
				seen[target] = true
				out[#out + 1] = target
			end
		end
	end
	return out
end

function Graph:elements_of_class(class)
	return self._by_class[class] or {}
end

function Graph:interaction_nodes()
	return self:elements_of_class(C.INTERACTION_ELEMENT)
end

-- The ElementInteraction whose dummy spawns at `position`, or nil. Returns nil
-- when two elements share the point: an ambiguous answer is worse than none, and
-- the caller falls back to interaction state alone.
function Graph:node_at_position(position)
	local key = position_key(position)
	if not key then return nil end
	local bucket = self._by_position[key]
	if not bucket then return nil end
	if #bucket > 1 then
		Log:debug("position %s maps to %d interaction elements; treating as unresolved", key, #bucket)
		return nil
	end
	return bucket[1]
end

-- The sequence-trigger elements watching a world unit. This is the third and last
-- element-resolution path, and the only one that reaches a prop carrying its own
-- interaction extension rather than an ElementInteraction dummy.
function Graph:sequence_triggers_for_unit(unit_id)
	if unit_id == nil then return {} end
	return self._by_unit_id[unit_id] or {}
end

function Graph:stats()
	local n = 0
	for _ in pairs(self._nodes) do n = n + 1 end
	local positions = 0
	for _ in pairs(self._by_position) do positions = positions + 1 end
	return {
		elements = n,
		interactions = #self:interaction_nodes(),
		positions = positions,
		generation = self._generation,
		built = self._built,
	}
end

return Graph
