-- Enhanced Team AI (loud) :: headless test support -- minimal PAYDAY 2 stand-in
--
-- Provides just enough of the engine surface for the mod's modules to load and
-- run outside the game. Two things here are deliberately hostile, because the
-- real engine is hostile in exactly these ways and a friendlier stand-in would
-- let a crash-on-hardware bug pass the suite:
--
--   * Vector3 values are tagged, and mvector3.* raises on a bare {x,y,z} table --
--     the native bindings access-violate (CTD) on one.
--   * opaque_key() objects raise on `<`, because unit:key() returns userdata and
--     table.sort over raw keys dies with "attempt to compare two userdata values".
--
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game exactly.

local M = { _root = ".", _log = {}, _time = 0 }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the mod global with a clean namespace so a test group starts fresh.
function M.fresh()
	_G.EnhancedTeamAILoud = { VERSION = "test", mod_path = M._root .. "/" }
	return _G.EnhancedTeamAILoud
end

-- Load a mod module into the current namespace and return whatever it does.
function M.load(rel)
	local chunk, err = loadfile(M.mod_file(rel))
	if not chunk then error("could not load " .. rel .. ": " .. tostring(err)) end
	return chunk()
end

-- Deterministic virtual clock (TimerManager:game():time()).
function M.set_time(t) M._time = t end
function M.time() return M._time end

-- Captured lines written through the global log(); useful for assertions.
function M.log_lines() return M._log end
function M.clear_log() M._log = {} end

--============================================================================
-- engine globals
--============================================================================

local VEC3_MT = { __name = "Vector3" }
M._vec3_mt = VEC3_MT

local function require_vec3(v, fn, argn)
	if type(v) ~= "table" or getmetatable(v) ~= VEC3_MT then
		error(string.format("mvector3.%s: arg #%d must be a Vector3, got %s", fn, argn, type(v)), 3)
	end
end

function M.is_vec3(v)
	return type(v) == "table" and getmetatable(v) == VEC3_MT or false
end

function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	M._time = opts.time or 0
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__ETAL_SAVEPATH or (M._root .. "/tests/tmp/")

	_G.Vector3 = function(x, y, z)
		return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VEC3_MT)
	end
	_G.mvector3 = {
		distance = function(a, b)
			require_vec3(a, "distance", 1)
			require_vec3(b, "distance", 2)
			local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
			return math.sqrt(dx * dx + dy * dy + dz * dz)
		end,
		distance_sq = function(a, b)
			require_vec3(a, "distance_sq", 1)
			require_vec3(b, "distance_sq", 2)
			local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
			return dx * dx + dy * dy + dz * dz
		end,
		copy = function(v)
			require_vec3(v, "copy", 1)
			return _G.Vector3(v.x, v.y, v.z)
		end,
	}

	_G.alive = function(u)
		if not u then return false end
		if type(u) ~= "table" then
			error("alive: expected a unit-like object, got " .. type(u), 2)
		end
		return u._alive ~= false
	end

	_G.TimerManager = {
		game = function() return { time = function() return M._time end } end,
	}

	_G.Network = { is_server = function() return M._is_server ~= false end }
	M._is_server = opts.is_server ~= false

	_G.AIAttentionObject = {
		REACT_IDLE = 1, REACT_CURIOUS = 2, REACT_CHECK = 3, REACT_SUSPICIOUS = 4,
		REACT_SURPRISED = 5, REACT_SCARED = 6, REACT_AIM = 7, REACT_ARREST = 8,
		REACT_DISARM = 9, REACT_SHOOT = 10, REACT_MELEE = 11, REACT_COMBAT = 12,
		REACT_SPECIAL_ATTACK = 13,
	}
	_G.AIAttentionObject.REACT_MIN = 1
	_G.AIAttentionObject.REACT_MAX = 13

	_G.managers = opts.managers or {}
	M.install_groupai(opts.groupai)
	M.install_logic_tables()
end

function M.set_server(v) M._is_server = v and true or false end

--============================================================================
-- managers.groupai:state()
--============================================================================

function M.install_groupai(opts)
	opts = opts or {}
	local state = {
		_whisper = opts.whisper_mode ~= false,
		_hot = opts.enemy_weapons_hot or false,
		_assault = opts.assault_mode or false,
		_criminals = opts.criminals or {},
		_listeners = {},
		_whisper_change_t = 0,
	}
	function state:whisper_mode() return self._whisper end
	function state:whisper_mode_change_t() return self._whisper_change_t end
	function state:enemy_weapons_hot() return self._hot end
	function state:get_assault_mode() return self._assault end
	function state:all_criminals() return self._criminals end
	function state:add_listener(key, events, clbk)
		self._listeners[key] = { events = events, clbk = clbk }
	end
	function state:remove_listener(key) self._listeners[key] = nil end

	-- Test drivers -----------------------------------------------------------
	function state:_go_loud()
		self._whisper = false
		self._whisper_change_t = M._time
		self._hot = true
		for _, l in pairs(self._listeners) do
			for _, e in ipairs(l.events) do
				if e == "enemy_weapons_hot" then l.clbk() end
			end
		end
	end
	function state:_set_whisper(v)
		self._whisper = v and true or false
		self._whisper_change_t = M._time
	end

	_G.managers = _G.managers or {}
	_G.managers.groupai = { state = function() return state end }
	M._groupai = state
	return state
end

function M.groupai() return M._groupai end

--============================================================================
-- engine logic tables (the patch targets)
--============================================================================
-- Each slot holds a sentinel that records the call and returns a recognisable
-- value, so a test can prove the wrapper called through to the original and
-- returned its values unaltered.

M.calls = {}

local function sentinel(name, ret)
	return function(...)
		M.calls[#M.calls + 1] = { name = name, n = select("#", ...), args = { ... } }
		if ret then return ret(...) end
	end
end

-- The patchable surface: table name -> { field = default return builder }.
M.PATCH_SLOTS = {
	{ "TeamAILogicIdle", "_get_priority_attention" },
	{ "TeamAILogicAssault", "_upd_enemy_detection" },
	{ "TeamAILogicAssault", "update" },
	{ "TeamAILogicIdle", "on_long_dis_interacted" },
	{ "CopLogicAttack", "_update_cover" },
	{ "CopLogicAttack", "_chk_wants_to_take_cover" },
}

function M.install_logic_tables()
	M.calls = {}

	-- teamailogicbase.lua:96, verbatim. The mod must route its chosen target
	-- through this rather than reading `settings.reaction` directly, or a cool
	-- or immobilised bot gets a reaction the engine would have clamped.
	_G.TeamAILogicBase = {
		_exit = sentinel("TeamAILogicBase._exit"),
		_chk_reaction_to_attention_object = function(data, attention_data, stationary)
			local settings_reaction = attention_data.settings and attention_data.settings.reaction
				or attention_data.reaction
			if not attention_data.is_person then return settings_reaction end
			if data.cool then
				return math.min(settings_reaction, _G.AIAttentionObject.REACT_SURPRISED)
			elseif stationary then
				return math.min(settings_reaction, _G.AIAttentionObject.REACT_SHOOT)
			end
			return settings_reaction
		end,
	}

	_G.TeamAILogicIdle = {
		-- Mirrors the vanilla contract: returns (attention, priority_slot, reaction).
		_get_priority_attention = sentinel("TeamAILogicIdle._get_priority_attention", function(data)
			local best = data and data._mock_vanilla_pick
			if best then return best, best.mock_slot or 5, best.reaction end
			return nil, nil, nil
		end),
		on_long_dis_interacted = sentinel("TeamAILogicIdle.on_long_dis_interacted"),
	}

	_G.TeamAILogicAssault = {
		_upd_enemy_detection = sentinel("TeamAILogicAssault._upd_enemy_detection"),
		update = sentinel("TeamAILogicAssault.update"),
		mark_enemy = sentinel("TeamAILogicAssault.mark_enemy"),
	}

	_G.TeamAILogicTravel = {}
	_G.TeamAILogicDisabled = {}

	_G.CopLogicAttack = {
		-- coplogicattack.lua:1501, verbatim.
		_can_move = function(data)
			return not data.objective or not data.objective.pos or not data.objective.in_place
		end,
		_update_cover = sentinel("CopLogicAttack._update_cover"),
		_chk_wants_to_take_cover = sentinel("CopLogicAttack._chk_wants_to_take_cover", function() return false end),
	}
	_G.CopLogicIdle = { _get_priority_attention = sentinel("CopLogicIdle._get_priority_attention") }

	_G.TeamAIBrain = {
		_logics = {
			idle = _G.TeamAILogicIdle,
			assault = _G.TeamAILogicAssault,
			travel = _G.TeamAILogicTravel,
			disabled = _G.TeamAILogicDisabled,
		},
	}
end

-- Snapshot of every patchable slot's current function identity. Comparing two
-- fingerprints proves whether the mod replaced anything at all.
function M.fingerprint()
	local fp = {}
	for _, slot in ipairs(M.PATCH_SLOTS) do
		local tbl = _G[slot[1]]
		fp[slot[1] .. "." .. slot[2]] = tbl and tbl[slot[2]] or nil
	end
	return fp
end

function M.fingerprints_equal(a, b)
	for k, v in pairs(a) do if b[k] ~= v then return false, k end end
	for k, v in pairs(b) do if a[k] ~= v then return false, k end end
	return true
end

function M.clear_calls() M.calls = {} end

function M.called(name)
	for _, c in ipairs(M.calls) do if c.name == name then return c end end
	return nil
end

function M.call_count(name)
	local n = 0
	for _, c in ipairs(M.calls) do if c.name == name then n = n + 1 end end
	return n
end

--============================================================================
-- opaque engine keys
--============================================================================
-- `unit:key()` returns USERDATA in-engine. Userdata has no `<` operator, so
-- table.sort over raw keys raises "attempt to compare two userdata values" --
-- and because ticks are pcall-guarded, the mod would then silently do nothing
-- every tick while spamming the log. The correct pattern being defended is:
-- sort a tostring(k) projection, keep the raw key as the map identity.

local OPAQUE_MT = {
	__name = "OpaqueEngineKey",
	__lt = function()
		error("attempt to compare two opaque engine keys " ..
			"(userdata has no < operator -- sort a tostring() projection instead)", 2)
	end,
	__le = function()
		error("attempt to compare two opaque engine keys " ..
			"(userdata has no <= operator -- sort a tostring() projection instead)", 2)
	end,
}
OPAQUE_MT.__tostring = function(self) return "key:" .. rawget(self, "_name") end

function M.opaque_key(name)
	return setmetatable({ _name = tostring(name) }, OPAQUE_MT)
end

function M.is_opaque_key(v)
	return type(v) == "table" and getmetatable(v) == OPAQUE_MT
end

--============================================================================
-- fixtures
--============================================================================

local unit_seq = 0

-- A unit stand-in with the accessors the mod actually touches.
function M.unit(opts)
	opts = opts or {}
	unit_seq = unit_seq + 1
	local name = opts.name or ("unit" .. unit_seq)
	local key = M.opaque_key(name)
	local pos = opts.position or _G.Vector3(0, 0, 0)
	local u = {
		_alive = opts.alive ~= false,
		_name = name,
		_health = opts.health_ratio or 1,
	}
	function u:key() return key end
	function u:position() return pos end
	function u:base()
		return {
			is_local_player = opts.is_local_player or nil,
			_tweak_table = opts.tweak_table or "criminal",
			char_tweak = function() return opts.char_tweak or {} end,
		}
	end
	function u:movement()
		return {
			m_pos = function() return pos end,
			m_head_pos = function() return _G.Vector3(pos.x, pos.y, pos.z + 100) end,
			need_revive = function() return opts.need_revive or false end,
			downed = function() return opts.downed or false end,
			current_state_name = function() return opts.state_name or "standard" end,
		}
	end
	function u:character_damage()
		return {
			health_ratio = function() return u._health end,
			need_revive = function() return opts.need_revive or false end,
			arrested = function() return opts.arrested or false end,
			down_time = function() return opts.down_time or 0 end,
		}
	end
	local brain = opts.brain or {}
	-- What this bot has actually detected. The mod may only ever reason about
	-- this set -- see world/threats.lua -- which is what keeps it from being a
	-- wallhack.
	brain._logic_data = brain._logic_data or { detected_attention_objects = opts.detected or {} }
	function u:brain() return brain end
	return u
end

-- The values GroupAIStateBase actually writes to record.status. Only "disabled"
-- and "electrified" mean the teammate is down and recoverable: "dead" is set by
-- unregister_criminal (:1627) and on_criminal_neutralized (:1885), "removed" at
-- :2980. A stand-in that let `status` be any truthy string would hide the bug
-- where a corpse is modelled as a rescuable casualty.
M.CRIMINAL_STATUS = { disabled = true, electrified = true, dead = true, removed = true }

-- A criminal record shaped like GroupAIStateBase's, as returned by all_criminals().
function M.criminal(opts)
	opts = opts or {}
	local unit = opts.unit or M.unit(opts)
	if opts.status then
		assert(M.CRIMINAL_STATUS[opts.status],
			"the engine never writes record.status = " .. tostring(opts.status))
	end
	return {
		unit = unit,
		ai = opts.ai ~= false,
		status = opts.status,
		m_pos = unit:position(),
		is_deployable = opts.is_deployable or nil,
	}
end

--============================================================================
-- character tweak data
--============================================================================
-- Mirrors lib/tweak_data/charactertweakdata.lua for the two fields this mod
-- reads. Getting this wrong is not a detail: `is_very_dangerous` is set by
-- coplogicbase.lua:795 for `taser` and `spooc` ONLY, so a stand-in that let a
-- test declare a Bulldozer "very dangerous" would validate the mod against an
-- engine that does not exist -- which is exactly how a dead feature shipped
-- green once already.

-- Verified against charactertweakdata.lua: every character with a
-- `priority_shout`, which is the engine's own criterion for "special worth
-- calling out" (used by TeamAILogicAssault.find_enemy_to_mark:222).
M.PRIORITY_SHOUT = {
	tank = "f30", piggydozer = "f30", snowman_boss = "f30",
	shield = "f31", marshal_shield = "f31",
	taser = "f32",
	spooc = "f33",
	sniper = "f34", marshal_marksman = "f34",
	phalanx_minion = "f45",
	medic = "f47",
}

-- coplogicbase.lua:795, verbatim.
M.VERY_DANGEROUS = { taser = true, spooc = true }

M.SHIELD_TWEAK = { shield = true, marshal_shield = true, phalanx_minion = true }

-- An attention_data record shaped like the engine's, as consumed by
-- TeamAILogicIdle._get_priority_attention.
--
-- `is_very_dangerous`, `is_shield` and `char_tweak` are DERIVED from the
-- character type, exactly as the engine derives them. A test names a character
-- (`tweak_table = "tank"`); it cannot hand itself a flag the engine would not
-- have set.
function M.attention(opts)
	opts = opts or {}
	local unit = opts.unit or M.unit(opts)
	local tweak_table = opts.tweak_table or "cop"

	local char_tweak = {
		priority_shout = M.PRIORITY_SHOUT[tweak_table],
		priority_shout_max_dis = (tweak_table == "spooc") and 700 or nil,
	}

	return {
		unit = unit,
		u_key = unit:key(),
		identified = opts.identified ~= false,
		verified = opts.verified ~= false,
		nearly_visible = opts.nearly_visible or false,
		is_person = opts.is_person ~= false,
		m_pos = opts.m_pos or unit:position(),
		dis = opts.dis or 500,
		verified_dis = opts.verified_dis or opts.dis or 500,
		reaction = opts.reaction or _G.AIAttentionObject.REACT_COMBAT,
		alert_t = opts.alert_t,
		dmg_t = opts.dmg_t,
		mark_t = opts.mark_t,
		tweak_table = tweak_table,
		is_very_dangerous = M.VERY_DANGEROUS[tweak_table] or nil,
		is_shield = M.SHIELD_TWEAK[tweak_table] or nil,
		char_tweak = char_tweak,
		criminal_record = opts.criminal_record,
		-- The engine's static per-contact reaction ceiling. reaction_func clamps
		-- this down; it is never what a caller should return directly.
		settings = opts.settings or { reaction = opts.reaction or _G.AIAttentionObject.REACT_COMBAT },
		mock_slot = opts.mock_slot,
	}
end

-- A logic `data` blob shaped like the engine's per-bot logic data.
function M.logic_data(opts)
	opts = opts or {}
	local unit = opts.unit or M.unit({ name = opts.name })
	return {
		unit = unit,
		key = unit:key(),
		t = opts.t or M._time,
		m_pos = opts.m_pos or unit:position(),
		name = opts.name_state or "assault",
		logic = opts.logic or _G.TeamAILogicAssault,
		internal_data = opts.internal_data or {},
		detected_attention_objects = opts.attention_objects or {},
		attention_obj = opts.attention_obj,
		objective = opts.objective,
		char_tweak = opts.char_tweak or {},
		cool = opts.cool or false,
		_mock_vanilla_pick = opts.vanilla_pick,
	}
end

return M
