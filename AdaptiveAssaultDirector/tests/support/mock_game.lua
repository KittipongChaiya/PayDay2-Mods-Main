-- Adaptive Assault Director :: headless test support -- PAYDAY 2 stand-in.
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game.

local M = { _root = "." }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the mod global with a clean namespace so a test group starts fresh.
function M.fresh_aad()
	_G.AdaptiveAssaultDirector = {}
	return _G.AdaptiveAssaultDirector
end

-- Load a mod module into the current namespace.
function M.load(rel)
	local chunk, err = loadfile(M.mod_file(rel))
	if not chunk then error("could not load " .. rel .. ": " .. tostring(err)) end
	return chunk()
end

function M.load_all(list)
	for _, rel in ipairs(list) do M.load(rel) end
	return _G.AdaptiveAssaultDirector
end

-- The game global used to validate engine units before member access.
function _G.alive(u)
	return u ~= nil and u._alive ~= false
end

-- A player entry as it appears in state:all_player_criminals(). health_ratio
-- of nil models a Husk (remote player) whose damage ext lacks the method.
function M.make_player(health_ratio, is_alive)
	local dmg = {}

	if health_ratio ~= nil then
		function dmg:health_ratio()
			return health_ratio
		end
	end

	local unit = { _alive = is_alive ~= false }

	function unit:character_damage()
		return dmg
	end

	return { unit = unit }
end

-- The slice of the engine `managers` root that snapshot reads. All methods
-- are colon-callable, matching the game.
function M.make_managers(opts)
	opts = opts or {}
	local players = opts.players or {}

	local state = {
		_downs_during_assault = opts.downs or 0,
	}

	function state:num_alive_players()
		return opts.alive or #players
	end

	function state:all_player_criminals()
		return players
	end

	local groupai = {}

	function groupai:state()
		return state
	end

	local enemy = {}

	function enemy:all_enemies()
		return opts.enemies or {}
	end

	local statistics = {}

	function statistics:session_total_kills()
		return opts.kills or 0
	end

	return { groupai = groupai, enemy = enemy, statistics = statistics }
end

-- Faithful SuperBLT-style hooks: the class method is wrapped ONCE per
-- (class, method); registered pre/post functions chain in order and the
-- original's return values are preserved. That is what lets a test prove
-- the mod chains rather than replaces.
function M.make_hooks()
	local registry = {}
	local Hooks = {}

	local function chain_for(class, method)
		for _, e in ipairs(registry) do
			if e.class == class and e.method == method then
				return e
			end
		end

		local entry = { class = class, method = method, pre = {}, post = {}, orig = class[method] }

		class[method] = function(s, ...)
			for _, h in ipairs(entry.pre) do
				h.fn(s, ...)
			end

			local r1, r2, r3 = entry.orig(s, ...)

			for _, h in ipairs(entry.post) do
				h.fn(s, ...)
			end

			return r1, r2, r3
		end

		registry[#registry + 1] = entry

		return entry
	end

	function Hooks:PreHook(class, method, id, fn)
		local e = chain_for(class, method)
		e.pre[#e.pre + 1] = { id = id, fn = fn }
	end

	function Hooks:PostHook(class, method, id, fn)
		local e = chain_for(class, method)
		e.post[#e.post + 1] = { id = id, fn = fn }
	end

	local function remove(list, id)
		for i = #list, 1, -1 do
			if list[i].id == id then
				table.remove(list, i)
			end
		end
	end

	function Hooks:RemovePreHook(id)
		for _, e in ipairs(registry) do
			remove(e.pre, id)
		end
	end

	function Hooks:RemovePostHook(id)
		for _, e in ipairs(registry) do
			remove(e.post, id)
		end
	end

	return Hooks
end

-- Reduced but structurally faithful GroupAIStateBesiege: the assault phase
-- machine, force/force_pool arithmetic, and break scheduling mirror
-- groupaistatebesiege.lua :411-:455, :468-:549, :756-:790. Sustain duration
-- uses the min/max midpoint instead of math.random so tests are exact.
function M.besiege_class()
	local B = {}
	B.__index = B

	function B.new(difficulty_index)
		local self = setmetatable({}, B)
		self._t = 0
		self._difficulty_index = difficulty_index or 3
		self._tweak_data = {
			assault = {
				force = { 3, 5, 7, 9 },
				force_balance_mul = { 1, 1, 1, 1 },
				force_pool = { 20, 40, 60, 80 },
				force_pool_balance_mul = { 1, 1, 1, 1 },
				anticipation_duration = 30,
				build_duration = 15,
				sustain_duration_min = { 60, 80, 100, 120 },
				sustain_duration_max = { 120, 160, 200, 240 },
				sustain_duration_balance_mul = { 1, 1, 1, 1 },
				fade_duration = 5,
				delay = { 30, 25, 20, 15 },
			},
		}
		self._task_data = { assault = {}, regroup = {}, recon = {} }
		self._downs_during_assault = 0

		return self
	end

	function B:_get_difficulty_dependent_value(tbl)
		return tbl[self._difficulty_index]
	end

	function B:_get_balancing_multiplier(tbl)
		return tbl[self._difficulty_index]
	end

	function B:update(t, dt)
		self._t = t
	end

	function B:_begin_assault_task()
		local assault_task = self._task_data.assault
		assault_task.active = true
		assault_task.next_dispatch_t = nil
		assault_task.phase = "anticipation"
		assault_task.phase_end_t = self._t + self._tweak_data.assault.anticipation_duration
		assault_task.force = math.ceil(self:_get_difficulty_dependent_value(self._tweak_data.assault.force)
			* self:_get_balancing_multiplier(self._tweak_data.assault.force_balance_mul))
		assault_task.force_spawned = 0
	end

	function B:_upd_assault_task()
		local task_data = self._task_data.assault

		if not task_data.active then
			return
		end

		local t = self._t
		local force_pool = self:_get_difficulty_dependent_value(self._tweak_data.assault.force_pool)
			* self:_get_balancing_multiplier(self._tweak_data.assault.force_pool_balance_mul)
		local task_spawn_allowance = force_pool - task_data.force_spawned

		if task_data.phase == "anticipation" then
			if t > task_data.phase_end_t then
				task_data.phase = "build"
				task_data.phase_end_t = t + self._tweak_data.assault.build_duration
			end
		elseif task_data.phase == "build" then
			if task_spawn_allowance <= 0 then
				task_data.phase = "fade"
				task_data.phase_end_t = t + self._tweak_data.assault.fade_duration
			elseif t > task_data.phase_end_t then
				local sustain_duration = (self:_get_difficulty_dependent_value(self._tweak_data.assault.sustain_duration_min)
					+ self:_get_difficulty_dependent_value(self._tweak_data.assault.sustain_duration_max)) / 2
				task_data.phase = "sustain"
				task_data.phase_end_t = t + sustain_duration
			end
		elseif task_data.phase == "sustain" then
			if task_spawn_allowance <= 0 or task_data.phase_end_t < t then
				task_data.phase = "fade"
				task_data.phase_end_t = t + self._tweak_data.assault.fade_duration
			end
		elseif task_data.phase == "fade" then
			if t > task_data.phase_end_t then
				task_data.active = nil
				task_data.phase = nil
				self._task_data.regroup.active = true
			end
		end
	end

	function B:_end_regroup_task()
		if self._task_data.regroup.active then
			self._task_data.regroup.active = nil

			if not self._task_data.assault.next_dispatch_t then
				self._task_data.assault.next_dispatch_t = self._t
					+ self:_get_difficulty_dependent_value(self._tweak_data.assault.delay)
			end
		end
	end

	return B
end

return M
