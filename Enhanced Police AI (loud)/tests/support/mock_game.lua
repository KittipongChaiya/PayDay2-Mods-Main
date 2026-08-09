-- Enhanced Police AI :: headless test support -- PAYDAY 2 / LuaJIT stand-in
--
-- Provides enough of the engine surface for the mod's modules to load and run
-- outside the game. Two things here are more than stubs, because the mod's central
-- claim depends on them being faithful:
--
--   * make_hooks() is a real SuperBLT Hooks implementation -- it wraps the method
--     on the class table exactly as BLT does, chains multiple hooks, and preserves
--     the original's return values. That is what lets a test prove the mod chains
--     rather than replaces, and lets hook bodies be exercised end to end.
--   * besiege_class() carries a reduced but structurally faithful copy of
--     GroupAIStateBesiege's assault decision branches (see groupaistatebesiege.lua
--     :3097-3121). The mod works by shaping the inputs those branches read, so a
--     test can only prove shaping works against a body that reads them the same way.
--
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game -- either a native
-- `luajit` or the bundled one via tests/run.py.

local M = { _root = ".", _log = {}, _time = 0 }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the mod global with a clean namespace so a test group starts fresh.
function M.fresh_epa()
	_G.EnhancedPoliceAI = {}
	return _G.EnhancedPoliceAI
end

-- Load a mod module into the current namespace and return whatever it does.
function M.load(rel)
	local chunk, err = loadfile(M.mod_file(rel))
	if not chunk then error("could not load " .. rel .. ": " .. tostring(err)) end
	return chunk()
end

-- Load the modules a test group needs, in order, into a fresh namespace.
function M.load_all(list)
	for _, rel in ipairs(list) do M.load(rel) end
	return _G.EnhancedPoliceAI
end

-- Deterministic virtual clock (TimerManager:game():time()).
function M.set_time(t) M._time = t end
function M.time() return M._time end

function M.log_lines() return M._log end
function M.clear_log() M._log = {} end

-- Recursive copy, used to photograph live state before a cycle so the dormancy
-- invariant can be asserted by comparing the tree afterwards. Table keys are
-- copied by reference (the mod never rekeys), values recursively.
function M.deep_copy(v, seen)
	if type(v) ~= "table" then return v end
	seen = seen or {}
	if seen[v] then return seen[v] end
	local out = {}
	seen[v] = out
	for k, val in pairs(v) do out[k] = M.deep_copy(val, seen) end
	return setmetatable(out, getmetatable(v))
end

-- A function that fails the test if it is ever called. Used to assert the mod
-- never reaches an API it promised not to touch (spawning, tweak mutation).
function M.trap_fn(name)
	return function()
		error("forbidden call reached: " .. tostring(name), 2)
	end
end

--============================================================================
-- Engine globals
--============================================================================
function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	M._time = opts.time or 0
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__EPA_SAVEPATH or (M._root .. "/tests/tmp/")

	_G.TimerManager = {
		game = function()
			return { time = function() return M._time end }
		end,
	}

	_G.Network = { is_server = function() return opts.is_server ~= false end }
	_G.Global = opts.global or { game_settings = { single_player = false } }
	_G.managers = opts.managers or {}
	_G.tweak_data = opts.tweak_data or M.tweak_data()

	-- Vector helpers the engine exposes as userdata; plain tables are enough here.
	_G.mvector3 = {
		distance_sq = function(a, b)
			local dx, dy, dz = (a.x or 0) - (b.x or 0), (a.y or 0) - (b.y or 0), (a.z or 0) - (b.z or 0)
			return dx * dx + dy * dy + dz * dz
		end,
		copy = function(v) return { x = v.x, y = v.y, z = v.z } end,
	}

	-- The BLT hook surface. Absent by default: modules must feature-detect it.
	_G.Hooks = opts.hooks or nil

	-- The GroupAI classes are absent by default for the same reason.
	_G.GroupAIStateBesiege = opts.besiege_class or nil
	_G.GroupAIStateBase = opts.base_class or nil
end

-- Remove everything install_engine and the class builders put into _G, so the
-- no-global-pollution test can diff a clean environment.
function M.uninstall_engine()
	for _, k in ipairs({
		"log", "SavePath", "TimerManager", "Network", "Global", "managers",
		"tweak_data", "mvector3", "Hooks", "GroupAIStateBesiege", "GroupAIStateBase",
	}) do
		_G[k] = nil
	end
end

--============================================================================
-- SuperBLT Hooks stand-in (faithful)
--============================================================================
-- PreHook: body runs before the original, with the same arguments.
-- PostHook: original runs first, its return values are preserved, then the body
-- runs with the same arguments. Multiple hooks on one method chain in install
-- order, which is what the compatibility claim rests on.
function M.make_hooks()
	local H = { _hooks = {}, _order = {}, _wrapped = {}, calls = {} }

	local function ensure_wrapped(cls, method)
		local slot = H._wrapped[cls] and H._wrapped[cls][method]
		if slot then return slot end

		local original = cls[method]
		slot = { original = original, pre = {}, post = {} }
		H._wrapped[cls] = H._wrapped[cls] or {}
		H._wrapped[cls][method] = slot

		cls[method] = function(...)
			for i = 1, #slot.pre do slot.pre[i](...) end
			local res = { slot.original(...) }
			for i = 1, #slot.post do slot.post[i](...) end
			return unpack(res)
		end
		return slot
	end

	local function add(kind)
		return function(_self, cls, method, id, fn)
			if type(cls) ~= "table" then error("Hooks: class must be a table", 2) end
			if type(cls[method]) ~= "function" then error("Hooks: no such method " .. tostring(method), 2) end
			local slot = ensure_wrapped(cls, method)
			local list = kind == "pre" and slot.pre or slot.post
			list[#list + 1] = fn
			H._hooks[id] = { kind = kind, cls = cls, method = method, fn = fn }
			H._order[#H._order + 1] = id
		end
	end

	H.PreHook = add("pre")
	H.PostHook = add("post")

	function H.Add(_self, name, id, fn)
		H._hooks[id] = { kind = "add", event = name, fn = fn }
		H._order[#H._order + 1] = id
	end

	function H.installed(id) return H._hooks[id] ~= nil end
	function H.count() return #H._order end
	function H.ids() return H._order end

	-- Invoke a registered hook body directly, bypassing the wrapped method.
	function H.call(id, ...)
		local h = H._hooks[id]
		if not h then error("no hook registered under id " .. tostring(id), 2) end
		return h.fn(...)
	end

	return H
end

--============================================================================
-- tweak_data
--============================================================================
-- The leaves the mod reads. Values match vanilla Overkill, so a test asserting
-- "the mod did not change the balance numbers" is a real assertion.
function M.tweak_data()
	return {
		group_ai = {
			smoke_and_flash_grenade_timeout = { 25, 40 },
			smoke_grenade_lifetime = 25,
			flash_grenade_lifetime = 6,
			besiege = {
				assault = {
					build_duration = 35,
					sustain_duration_min = { 40, 120, 160 },
					sustain_duration_max = { 40, 120, 160 },
					fade_duration = 5,
					force = { 14, 16, 17 },
					force_pool = { 150, 175, 225 },
				},
			},
		},
		drama = { low = 0.3, assault_fade_end = 0.5 },
	}
end

--============================================================================
-- Battlefield builders
--============================================================================
function M.pos(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end

-- One nav area. `criminals` / `police` are u_key -> u_data maps, exactly as
-- vanilla's area.criminal.units / area.police.units.
function M.area(id, opts)
	opts = opts or {}
	return {
		id = id,
		pos = opts.pos or M.pos(),
		pos_nav_seg = opts.nav_seg or id,
		nav_segs = opts.nav_segs or { [id] = true },
		neighbours = opts.neighbours or {},
		criminal = { units = opts.criminals or {} },
		police = { units = opts.police or {} },
		is_safe = opts.is_safe or nil,
	}
end

-- Wire areas into a bidirectional neighbour graph.
function M.link_areas(...)
	local list = { ... }
	for i = 1, #list - 1 do
		local a, b = list[i], list[i + 1]
		a.neighbours[b.id] = b
		b.neighbours[a.id] = a
	end
	return list
end

local function make_unit(u_key, u_data)
	local brain = {
		_objective = nil,
		objective = function(self) return self._objective end,
		set_objective = function(self, o) self._objective = o end,
		is_available_for_assignment = function() return true end,
		clbk_group_member_attention_identified = function() end,
	}
	local movement = {
		m_pos = function() return u_data.m_pos end,
		nav_tracker = function() return u_data.tracker end,
	}
	return {
		_alive = true,
		key = function() return u_key end,
		brain = function() return brain end,
		movement = function() return movement end,
		base = function() return { char_tweak = u_data.char_tweak } end,
	}
end

-- One police unit's u_data entry, as it appears in group.units and area.police.units.
function M.cop(u_key, opts)
	opts = opts or {}
	local u_data = {
		u_key = u_key,
		rank = opts.rank or 1,
		tactics = opts.tactics,
		tactics_map = opts.tactics_map,
		m_pos = opts.pos or M.pos(),
		char_tweak = opts.char_tweak or { chatter = {} },
		tracker = { nav_segment = function() return opts.nav_seg or 1 end },
	}
	u_data.unit = make_unit(u_key, u_data)
	return u_data
end

-- One criminal's entry, as it appears in _criminals / area.criminal.units.
-- `status` nil means an active, dangerous player; a string means downed/arrested.
function M.criminal(u_key, opts)
	opts = opts or {}
	local c = {
		u_key = u_key,
		status = opts.status,
		is_deployable = opts.is_deployable,
		m_pos = opts.pos or M.pos(),
		-- register_criminal stores the area directly on the record
		-- (groupaistatebase.lua:1588) and maintains engaged_force (:1222/:1231).
		area = opts.area,
		engaged_force = opts.engaged_force or 0,
		tracker = { nav_segment = function() return opts.nav_seg or 1 end },
	}
	c.unit = make_unit(u_key, c)
	return c
end

-- One enemy group. `units` is a u_key -> u_data map (use M.cop to build entries).
function M.group(id, opts)
	opts = opts or {}
	return {
		id = id,
		units = opts.units or {},
		has_spawned = opts.has_spawned ~= false,
		in_place_t = opts.in_place_t,
		is_chasing = opts.is_chasing,
		team = opts.team,
		objective = opts.objective or {
			type = "assault_area",
			area = opts.area,
			attitude = "avoid",
			pose = "stand",
			stance = "hos",
		},
	}
end

--============================================================================
-- GroupAIStateBesiege / GroupAIStateBase class stand-ins
--============================================================================
-- Structurally faithful reductions of the vanilla decision branches the mod
-- shapes. `_set_assault_objective_to_group` mirrors groupaistatebesiege.lua
-- :3097-3121: which branch it takes is decided by exactly the fields the mod
-- writes, so a test can prove that shaping an input changes vanilla's decision.
--
-- Every call is recorded on state._calls for assertions.
function M.besiege_class()
	local C = {}
	C.__index = C

	local function record(self, name, ...)
		self._calls[#self._calls + 1] = { name = name, args = { ... } }
	end

	function C:_upd_assault_task()
		record(self, "_upd_assault_task")
		local td = self._task_data.assault
		if not td.active then return end
		self:_assign_enemy_groups_to_assault(td.phase)
	end

	function C:_assign_enemy_groups_to_assault(phase)
		record(self, "_assign_enemy_groups_to_assault", phase)
		local ids = {}
		for id in pairs(self._groups) do ids[#ids + 1] = id end
		table.sort(ids)
		for _, id in ipairs(ids) do
			local group = self._groups[id]
			if group.has_spawned and group.objective.type == "assault_area" then
				-- :2702-2724 -- when every unit reports in place the move is complete:
				-- moving_out is cleared and in_place_t is stamped. This is the ONLY
				-- place vanilla sets in_place_t, so a squad that has just arrived has
				-- zero dwell and must wait before it can push. Modelled here as
				-- "arrives one cycle after the objective was assigned".
				if group.objective.moving_out then
					group.objective.moving_out = nil
					group.objective.moving_in = nil
					group.in_place_t = self._t
				end
				if not group.objective.moving_in then
					self:_set_assault_objective_to_group(group, phase)
				end
			end
		end
	end

	-- Transcribed from groupaistatebesiege.lua:2994-3292. Branch selection
	-- (:3097-3121), the charge precondition (:3073) and -- crucially -- the flank
	-- gate at :3171, `if not push and tactics_map and tactics_map.flank then`, are
	-- reproduced verbatim in structure.
	--
	-- That last one was omitted from the first version of this stand-in, and its
	-- absence is why a green test suite certified a flanking feature that could
	-- never fire in the real game: push and flank are mutually exclusive in vanilla,
	-- and the mod was setting push on exactly the squads it wanted to flank.
	--
	-- Records on the group: _decision (branch taken) and _used_flank (whether the
	-- alternate-approach search actually ran).
	function C:_set_assault_objective_to_group(group, phase)
		record(self, "_set_assault_objective_to_group", group, phase)
		if not group.has_spawned then return end

		local phase_is_anticipation = phase == "anticipation"
		local current = group.objective
		local approach, open_fire, push, pull_back, charge
		local leader_key, leader = self._determine_group_leader(group.units)
		local tactics_map

		if leader and leader.tactics then
			tactics_map = {}
			for _, name in ipairs(leader.tactics) do tactics_map[name] = true end
			if current.tactic and not tactics_map[current.tactic] then current.tactic = nil end

			-- :3073 -- charge needs a long dwell (or a short one with low drama), crew
			-- in the objective area, and the group already chasing.
			if tactics_map.charge and not current.moving_out and group.in_place_t
				and (self._t - group.in_place_t > 15
					or self._t - group.in_place_t > 4 and self._drama_data.amount <= _G.tweak_data.drama.low)
				and current.area and next(current.area.criminal.units)
				and group.is_chasing and not current.charge then
				charge = true
			end
		end

		-- :3097-3121
		if not current.moving_out then
			local has_criminals_close
			if current.area then
				for _, nb in pairs(current.area.neighbours) do
					if next(nb.criminal.units) then has_criminals_close = true break end
				end
			end

			if charge then
				push = true
			elseif not has_criminals_close or not group.in_place_t then
				approach = true
			elseif not phase_is_anticipation and not current.open_fire then
				open_fire = true
			elseif not phase_is_anticipation and group.in_place_t
				and (group.is_chasing or not tactics_map or not tactics_map.ranged_fire
					or self._t - group.in_place_t > 15) then
				push = true
			elseif phase_is_anticipation and current.open_fire then
				pull_back = true
			end
		end

		group._decision = open_fire and "open_fire" or push and "push"
			or approach and "approach" or pull_back and "pull_back" or nil
		group._used_flank = nil

		if open_fire then
			self:_set_objective_to_enemy_group(group, {
				type = "assault_area", area = current.area, open_fire = true,
				attitude = "engage", pose = "stand", stance = "hos", tactic = current.tactic,
			})
		elseif approach or push then
			-- :3154-3236, reduced: walk out from the objective area looking for crew.
			-- The flank branch at :3171 is gated on `not push`.
			local assault_area, from_area
			local to_search = { current.area }
			local found = { [current.area] = "init" }
			while #to_search > 0 do
				local search_area = table.remove(to_search, 1)
				if search_area and next(search_area.criminal.units) then
					local assault_from_here = true
					if not push and tactics_map and tactics_map.flank then
						local assault_from_area = found[search_area]
						if assault_from_area ~= "init" and assault_from_area then
							for _, u_data in pairs(assault_from_area.police.units) do
								if u_data.group and u_data.group ~= group
									and u_data.group.objective.type == "assault_area" then
									assault_from_here = false
									group._used_flank = true
									break
								end
							end
						end
					end
					if assault_from_here then
						assault_area, from_area = search_area, found[search_area]
						break
					end
				elseif search_area then
					for _, other in pairs(search_area.neighbours) do
						if not found[other] then
							to_search[#to_search + 1] = other
							found[other] = search_area
						end
					end
				end
			end

			if assault_area then
				local target = push and assault_area
					or (from_area == "init" and current.area or from_area)
				if push then
					self:_chk_group_use_flash_grenade(group, self._task_data.assault, nil)
					self:_chk_group_use_smoke_grenade(group, self._task_data.assault, nil)
				end
				group.is_chasing = group.is_chasing or push
				self:_set_objective_to_enemy_group(group, {
					type = "assault_area", area = target, stance = "hos",
					pose = push and "crouch" or "stand",
					attitude = push and "engage" or "avoid",
					moving_in = push or nil, open_fire = push or nil,
					pushed = push or nil, charge = charge,
				})
			end
		end
		return group._decision
	end

	-- :2949-2958 -- moving_out is set for ANY objective carrying an area, which is
	-- why it is useless as a "did this squad actually advance" signal.
	function C:_set_objective_to_enemy_group(group, grp_objective)
		group.objective = grp_objective
		if grp_objective.area then grp_objective.moving_out = true end
		grp_objective.assigned_t = self._t
	end

	function C._determine_group_leader(units)
		local best_rank, best_key, best
		for u_key, u_data in pairs(units) do
			if u_data.rank and (not best_rank or best_rank < u_data.rank) then
				best_rank, best_key, best = u_data.rank, u_key, u_data
			end
		end
		return best_key, best
	end

	local function grenade(kind)
		return function(self, group, task_data, detonate_pos)
			record(self, "_chk_group_use_" .. kind .. "_grenade", group, task_data, detonate_pos)
			if not task_data.use_smoke then return end
			for _, u_data in pairs(group.units) do
				if u_data.tactics_map and u_data.tactics_map[kind .. "_grenade"] then
					task_data.use_smoke = false
					task_data.use_smoke_timer = self._t + _G.tweak_data.group_ai.smoke_and_flash_grenade_timeout[1]
					self._grenades[#self._grenades + 1] = { kind = kind, group = group.id, t = self._t }
					return true
				end
			end
		end
	end
	C._chk_group_use_smoke_grenade = grenade("smoke")
	C._chk_group_use_flash_grenade = grenade("flash")

	function C:_begin_assault_task(areas)
		record(self, "_begin_assault_task", areas)
		self._task_data.assault.active = true
		self._task_data.assault.phase = "anticipation"
	end

	function C:on_enemy_unregistered(unit)
		record(self, "on_enemy_unregistered", unit)
	end

	function C:_assign_group_to_retire(group)
		record(self, "_assign_group_to_retire", group)
		group.objective = { type = "retire" }
		self._retired[#self._retired + 1] = group.id
	end

	function C:whisper_mode() return self._whisper_mode end
	function C:get_assault_mode() return self._assault_mode end
	function C:on_simulation_started() record(self, "on_simulation_started") end
	function C:on_simulation_ended() record(self, "on_simulation_ended") end

	-- Traps: the mod promised never to spawn or force an assault. Reaching one of
	-- these fails the test that installed it.
	C._spawn_in_group = M.trap_fn("GroupAIStateBesiege:_spawn_in_group")
	C._perform_group_spawning = M.trap_fn("GroupAIStateBesiege:_perform_group_spawning")
	C.force_spawn_group = M.trap_fn("GroupAIStateBesiege:force_spawn_group")
	C.force_end_assault_phase = M.trap_fn("GroupAIStateBesiege:force_end_assault_phase")

	return C
end

-- GroupAIStateBase carries only the lifecycle methods the mod hooks.
function M.base_class()
	local C = {}
	C.__index = C
	function C:on_simulation_started() end
	function C:on_simulation_ended() end
	function C:on_criminal_neutralized(unit) end
	return C
end

-- An instance of the besiege class. `opts.groups`, `opts.areas`, `opts.criminals`
-- take the builder outputs above; everything else has a vanilla-shaped default.
function M.besiege_state(class, opts)
	opts = opts or {}
	local s = setmetatable({}, class)

	s._t = opts.t or M._time
	s._calls = {}
	s._grenades = {}
	s._retired = {}
	s._ai_enabled = opts.ai_enabled ~= false
	s._enemy_weapons_hot = opts.weapons_hot ~= false
	s._whisper_mode = opts.whisper_mode or false
	s._assault_mode = opts.assault_mode
	s._assault_number = opts.assault_number or 1
	s._drama_data = { zone = opts.drama_zone or "low", amount = opts.drama_amount or 0 }
	s._groups = opts.groups or {}
	s._criminals = opts.criminals or {}
	s._char_criminals = opts.char_criminals or s._criminals
	s._player_criminals = opts.player_criminals or s._criminals
	s._task_data = opts.task_data or {
		assault = {
			active = opts.assault_active ~= false,
			phase = opts.phase or "sustain",
			phase_end_t = opts.phase_end_t or 999,
			force = 16,
			force_spawned = 0,
			target_areas = opts.target_areas or {},
			use_smoke = opts.use_smoke or false,
			use_smoke_timer = opts.use_smoke_timer or 0,
		},
		regroup = {},
	}
	return s
end

return M
