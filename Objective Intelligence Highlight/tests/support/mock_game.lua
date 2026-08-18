-- Objective Intelligence Highlight :: headless test support -- PAYDAY 2 stand-in
--
-- Provides just enough of the Diesel/PAYDAY 2 surface for the mod's modules to
-- load and run outside the game. The mod deliberately keeps every engine touch
-- point behind a thin module (present/*, core/hooks), so the great majority of
-- the decision logic is pure Lua and needs nothing from here beyond Vector3,
-- Color and a log sink.
--
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game exactly -- either a
-- native `luajit` or the bundled one via tests/run.py.

local M = { _root = ".", _log = {}, _time = 0 }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the OIH global with a clean namespace so a test group starts fresh.
function M.fresh()
	_G.ObjectiveIntel = { VERSION = "test", mod_path = M._root .. "/" }
	return _G.ObjectiveIntel
end

-- Load a mod module into the current OIH namespace and return whatever it does.
function M.load(rel)
	local chunk, err = loadfile(M.mod_file(rel))
	if not chunk then error("could not load " .. rel .. ": " .. tostring(err)) end
	return chunk()
end

-- Load the foundational modules every other module assumes are present.
-- Returns the namespace so callers can chain.
function M.load_core()
	local OIH = M.fresh()
	M.load("const.lua")
	M.load("log.lua")
	M.load("core/guard.lua")
	M.load("config.lua")
	return OIH
end

-- The module load order from lua/init.lua, minus the two engine entry points
-- (boot.lua and menu.lua) which need ModPath and the SuperBLT Hooks table.
M.MODULES = {
	"const.lua",
	"log.lua",
	"core/guard.lua",
	"config.lua",
	"core/events.lua",
	"mission/graph.lua",
	"mission/reachability.lua",
	"mission/state.lua",
	"classify/interaction.lua",
	"classify/category.lua",
	"policy/visibility.lua",
	"registry.lua",
	"adapters/api.lua",
	"present/palette.lua",
	"present/contour.lua",
	"present/waypoint.lua",
	"present/presenter.lua",
	"controller.lua",
	"core/hooks.lua",
	"selftest.lua",
}

-- Load the whole mod into a clean namespace, in the order init.lua uses.
function M.load_all()
	local OIH = M.fresh()
	for _, rel in ipairs(M.MODULES) do M.load(rel) end
	return OIH
end

--============================================================================
-- data-file readers
--============================================================================
-- The mod ships two JSON data files (the menu definition and the localisation
-- table) whose contents must stay in step with the settings schema. These
-- readers are deliberately minimal -- enough to check that agreement, not a
-- general JSON parser.

function M.read_file(rel)
	local f = io.open(M._root .. "/" .. rel, "r")
	if not f then return nil end
	local text = f:read("*a")
	f:close()
	return text
end

-- Every "key": "value" pair in the text, as a map. String values only.
function M.json_strings(text)
	local out = {}
	for key, value in tostring(text):gmatch('"([%w_]+)"%s*:%s*"([^"]*)"') do
		out[key] = value
	end
	return out
end

-- Every "key": "value" pair in order, so duplicates are detectable.
function M.json_string_pairs(text)
	local out = {}
	for key, value in tostring(text):gmatch('"([%w_]+)"%s*:%s*"([^"]*)"') do
		out[#out + 1] = { key = key, value = value }
	end
	return out
end

-- The brace-delimited blocks inside the top-level "items" array.
function M.json_items(text)
	local items_at = tostring(text):find('"items"')
	if not items_at then return {} end
	local out = {}
	local pos = items_at
	while true do
		local open = tostring(text):find("{", pos, true)
		if not open then break end
		local block = tostring(text):match("%b{}", open)
		if not block then break end
		out[#out + 1] = block
		pos = open + #block
	end
	return out
end

function M.set_time(t) M._time = t end
function M.log_lines() return M._log end
function M.clear_log() M._log = {} end

--============================================================================
-- engine stand-ins
--============================================================================

-- Vector3 values are TAGGED with a private metatable so the stand-ins enforce
-- the same type contract the real engine does: the native mvector3 bindings take
-- Vector3 userdata and access-violate on a plain Lua table. Tagging keeps a bare
-- {x,y,z} table distinguishable from a real vector in tests.
local VEC3_MT = { __name = "Vector3" }
M._vec3_mt = VEC3_MT

local COLOR_MT = { __name = "Color" }
M._color_mt = COLOR_MT

function M.is_vec3(v)
	return type(v) == "table" and getmetatable(v) == VEC3_MT or false
end

function M.is_color(v)
	return type(v) == "table" and getmetatable(v) == COLOR_MT or false
end

-- Install the global engine stand-ins. `opts.save_path` overrides where config
-- persistence writes (defaults to __OIH_SAVEPATH from the runner, else tests/tmp).
function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__OIH_SAVEPATH or (M._root .. "/tests/tmp/")

	_G.Vector3 = function(x, y, z)
		return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VEC3_MT)
	end

	COLOR_MT.__index = {
		with_alpha = function(self, a)
			return setmetatable({ r = self.r, g = self.g, b = self.b, a = a }, COLOR_MT)
		end,
	}
	_G.Color = setmetatable({}, {
		__call = function(_, r, g, b, a)
			-- Diesel's Color(a, r, g, b) 4-arg form is not used by this mod; the
			-- 3-arg form is r,g,b with implicit alpha 1.
			return setmetatable({ r = r or 0, g = g or 0, b = b or 0, a = a or 1 }, COLOR_MT)
		end,
	})
	_G.Color.white = setmetatable({ r = 1, g = 1, b = 1, a = 1 }, COLOR_MT)

	_G.alive = function(u)
		if u == nil then return false end
		if type(u) ~= "table" then
			error("alive: expected a unit-like object, got " .. type(u), 2)
		end
		return u._alive ~= false
	end

	_G.TimerManager = {
		game = function() return { time = function() return M._time end } end,
	}

	_G.Application = {
		error = function(...) M._log[#M._log + 1] = "Application:error " .. tostring((...)) end,
	}

	_G.Network = {
		is_server = function() return opts.is_server ~= false end,
		is_client = function() return opts.is_server == false end,
	}

	_G.managers = opts.managers or {}

	-- Only the carry table is needed: the mod reads `tweak_data.carry[id].type`
	-- to tell a body bag from loot, exactly as PlayerManager:sync_carry_data does.
	_G.tweak_data = opts.tweak_data or {
		carry = {
			money = { type = "medium" },
			weapon = { type = "heavy" },
			coke = { type = "coke_light" },
			artifact = { type = "light" },
			server = { type = "heavy" },
			person = { type = "being" },
			special_person = { type = "being" },
		},
	}
end

--============================================================================
-- mission-script fixtures
--============================================================================

-- Build a MissionScript stand-in from a flat list of element descriptors:
--   { id = 100, class = "ElementInteraction", values = { ... } }
-- Mirrors the two fields the mod reads off a live MissionScript: `_elements`
-- (id -> element) and `_element_groups` (class name -> array of elements).
function M.mission_script(descriptors)
	local elements, groups = {}, {}
	for _, d in ipairs(descriptors) do
		local values = d.values or {}
		values.on_executed = values.on_executed or {}
		if values.enabled == nil then values.enabled = true end
		local element = {
			_id = d.id,
			_editor_name = d.editor_name or ("element_" .. tostring(d.id)),
			_values = values,
		}
		function element:id() return self._id end
		function element:editor_name() return self._editor_name end
		function element:values() return self._values end
		function element:value(name) return self._values[name] end
		function element:enabled() return self._values.enabled end
		elements[d.id] = element
		groups[d.class] = groups[d.class] or {}
		table.insert(groups[d.class], element)
	end
	return { _elements = elements, _element_groups = groups }
end

-- Wrap one or more scripts the way managers.mission:scripts() returns them.
function M.mission_scripts(map)
	local out = {}
	for name, descriptors in pairs(map) do
		out[name] = M.mission_script(descriptors)
	end
	return out
end

-- Shorthand for an `on_executed` edge list.
function M.edges(...)
	local t = {}
	for _, id in ipairs({ ... }) do table.insert(t, { id = id, delay = 0 }) end
	return t
end

--============================================================================
-- unit stand-ins
--============================================================================

-- A unit with the extensions the presentation layer probes for. `opts`:
--   contour        -- false to omit the contour extension entirely
--   materials      -- number of materials exposing contour_color (default 1)
--   tweak          -- interaction tweak table
--   tweak_id       -- interaction tweak id
--   active         -- interaction:active()
--   position       -- Vector3
function M.unit(opts)
	opts = opts or {}
	local u = { _alive = true, _calls = {} }
	local pos = opts.position or _G.Vector3(0, 0, 0)

	function u:position() return pos end
	function u:id() return opts.id or 1 end
	function u:key() return opts.key or tostring(u) end

	if opts.contour ~= false then
		-- Models ContourExt's ORDERING, not just its call surface.
		--
		-- The engine keeps a priority-sorted list and only the entry at index 1 is
		-- ever applied to the materials: `add` inserts after every entry whose
		-- priority is <= its own and calls `_apply_top_preset()` only when the
		-- insert landed at index 1 (contourext.lua:332-346), and `_upd_color`
		-- reads `_contour_list[1]` (contourext.lua:709-716).
		--
		-- A stub that simply stored the colour would report success for a preset
		-- the engine never draws, which is exactly the class of bug this suite has
		-- to be able to see.
		local contour = { _list = {}, _adds = 0, _removes = 0, _sync_adds = 0, _applied = nil }

		local function preset_data(ctype)
			local ext = rawget(_G, "ContourExt")
			local types = ext and ext._types
			-- The engine indexes `self._types[type]` unguarded and would raise on an
			-- unregistered preset; reproducing that keeps registration honest.
			if not types or not types[ctype] then
				error("ContourExt: unknown preset '" .. tostring(ctype) .. "'", 2)
			end
			return types[ctype]
		end

		local function apply_top(self)
			local top = self._list[1]
			self._applied = top and (top.color or top.data.color) or nil
		end

		function contour:add(ctype, sync, multiplier, color)
			local data = preset_data(ctype)
			self._adds = self._adds + 1
			if sync then self._sync_adds = self._sync_adds + 1 end

			for _, setup in ipairs(self._list) do
				if setup.type == ctype then
					setup.color = color
					if self._list[1] == setup then apply_top(self) end
					return setup
				end
			end

			local setup = { type = ctype, sync = sync, color = color, data = data }
			local i = 1
			while self._list[i] and self._list[i].data.priority <= data.priority do
				i = i + 1
			end
			table.insert(self._list, i, setup)
			if i == 1 then apply_top(self) end
			return setup
		end

		function contour:remove(ctype)
			for i, setup in ipairs(self._list) do
				if setup.type == ctype then
					table.remove(self._list, i)
					self._removes = self._removes + 1
					if i == 1 then apply_top(self) end
					return
				end
			end
		end

		function contour:remove_by_id(id)
			self:remove(type(id) == "table" and id.type or id)
		end

		function contour:change_color(ctype, color)
			for _, setup in ipairs(self._list) do
				if setup.type == ctype then
					setup.color = color
					if self._list[1] == setup then apply_top(self) end
					return
				end
			end
		end

		function contour:has_id(ctype)
			for _, setup in ipairs(self._list) do
				if setup.type == ctype then return true end
			end
			return false
		end

		-- The colour the engine would actually be rendering right now.
		function contour:applied_color() return self._applied end

		-- The colour recorded against a preset, whether or not it is on top.
		function contour:color_of(ctype)
			for _, setup in ipairs(self._list) do
				if setup.type == ctype then return setup.color end
			end
			return nil
		end

		function contour:top_type()
			return self._list[1] and self._list[1].type or nil
		end

		function contour:preset_count() return #self._list end

		u._contour = contour
		function u:contour() return self._contour end
	else
		function u:contour() return nil end
	end

	local n_materials = opts.materials == nil and 1 or opts.materials
	function u:get_objects_by_type()
		local out = {}
		for i = 1, n_materials do
			out[i] = {
				variable_exists = function(_, name) return tostring(name) == "contour_color" end,
				set_variable = function() end,
			}
		end
		return out
	end

	if opts.interaction ~= false then
		-- `_contour_override` is the engine's own field name
		-- (interactionext.lua:740-742); using the same name here is what lets the
		-- suite see whether the mod hands ownership back correctly.
		local interaction = {
			tweak_data = opts.tweak_id,
			_tweak_data = opts.tweak or {},
			_active = opts.active ~= false,
			_disabled = opts.disabled or false,
			_contour_override = false,
			_contour_calls = 0,
			-- SpecialEquipmentInteractionExt's granted item. Set by the unit's
			-- extension config in-engine, which is why it exists on host and client.
			_special_equipment = opts.gives_equipment,
		}
		function interaction:active() return self._active end
		function interaction:disabled() return self._disabled end
		function interaction:set_contour_override(state) self._contour_override = state end
		function interaction:set_contour() self._contour_calls = self._contour_calls + 1 end
		u._interaction = interaction
		function u:interaction() return self._interaction end
	else
		function u:interaction() return nil end
	end

	-- Loot bags carry a CarryData extension naming what they are. Set from the
	-- unit's extension configuration in-engine (carrydata.lua:100-107).
	-- `latest_peer_id` is nil until PlayerManager:sync_carry_data sets it on the
	-- drop path, so its presence marks a bag a player threw down.
	if opts.carry_id ~= nil then
		local carry_data = { _carry_id = opts.carry_id, _latest_peer_id = opts.dropped_by }
		function carry_data:carry_id() return self._carry_id end
		function carry_data:latest_peer_id() return self._latest_peer_id end
		u._carry_data = carry_data
		function u:carry_data() return self._carry_data end
	end

	-- World-placed props carry an editor unit id, which is how mission scripts
	-- address them (MissionManager:runned_unit_sequence reads
	-- unit:unit_data().unit_id and falls back to unit:editor_id()).
	if opts.unit_id ~= nil then
		local unit_data = { unit_id = opts.unit_id }
		function u:unit_data() return unit_data end
		function u:editor_id() return opts.unit_id end
	end

	return u
end

-- Idstring stand-in: the mod only ever compares/tostring()s these.
_G.Idstring = _G.Idstring or function(s) return s end

--============================================================================
-- ContourExt stand-in
--============================================================================

-- A minimal ContourExt class table. Only the two fields the mod inspects are
-- present: `_types` (which it extends) and `indexed_types` (which it must leave
-- alone, because that array's positions are the contour sync wire format).
function M.install_contour_ext(opts)
	opts = opts or {}
	_G.ContourExt = {
		_types = {
			highlight = { priority = 4 },
			generic_interactable = { priority = 2, material_swap_required = true },
		},
		indexed_types = { "generic_interactable", "highlight" },
	}
	if opts.without_types then _G.ContourExt._types = nil end
	return _G.ContourExt
end

function M.remove_contour_ext()
	_G.ContourExt = nil
end

--============================================================================
-- SuperBLT hook system stand-in
--============================================================================

-- Records every PostHook installation and lets a test fire the post-call, so the
-- hook bodies can be exercised without the game. `opts.classes` overrides which
-- engine classes exist, for the feature-detection cases.
function M.install_blt_hooks(opts)
	opts = opts or {}
	local recorder = { installed = {}, by_id = {} }

	_G.Hooks = {
		PostHook = function(_, class, method, id, post_call)
			if opts.fail then error("PostHook refused") end
			recorder.installed[#recorder.installed + 1] = { class = class, method = method, id = id }
			recorder.by_id[id] = { class = class, method = method, call = post_call }
		end,
	}

	local present = opts.classes
	if present == nil then
		present = {
			ObjectInteractionManager = { "add_unit", "remove_unit" },
			BaseInteractionExt = { "set_active", "set_tweak_data", "selected", "unselect" },
			ObjectivesManager = {
				"activate_objective", "activate_objective_countdown",
				"complete_objective", "complete_objective_countdown", "remove_objective",
			},
			MissionScriptElement = { "set_enabled" },
		}
	end

	for name in pairs({
		ObjectInteractionManager = true, BaseInteractionExt = true,
		ObjectivesManager = true, MissionScriptElement = true,
	}) do
		_G[name] = nil
	end
	_G.CoreMissionScriptElement = nil

	for name, methods in pairs(present) do
		local class = {}
		for _, method in ipairs(methods) do class[method] = function() end end
		_G[name] = class
	end

	-- Fire a recorded post-call the way the engine would after the original ran.
	function recorder.fire(id, ...)
		local entry = recorder.by_id[id]
		if not entry then error("no hook recorded under id " .. tostring(id)) end
		entry.call(...)
	end

	function recorder.count()
		return #recorder.installed
	end

	return recorder
end

--============================================================================
-- HUDManager stand-in
--============================================================================

-- Reproduces the parts of HUDManager:add_waypoint the mod depends on, including
-- the detail that adding over an existing id replaces it.
function M.hud_manager(opts)
	opts = opts or {}
	local hud = { _waypoints = {}, _adds = 0, _removes = 0 }

	function hud:add_waypoint(id, data)
		if opts.fail_add then error("add_waypoint failed") end
		self._adds = self._adds + 1
		self._waypoints[id] = {
			init_data = data,
			bitmap = {
				_color = nil,
				set_color = function(bitmap, color) bitmap._color = color end,
			},
		}
	end

	function hud:remove_waypoint(id)
		if self._waypoints[id] then self._removes = self._removes + 1 end
		self._waypoints[id] = nil
	end

	function hud:get_waypoint_data(id)
		if opts.no_waypoint_data then return nil end
		return self._waypoints[id]
	end

	function hud:count()
		local n = 0
		for _ in pairs(self._waypoints) do n = n + 1 end
		return n
	end

	return hud
end

return M
