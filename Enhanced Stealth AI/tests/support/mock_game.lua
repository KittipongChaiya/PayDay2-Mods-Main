-- Enhanced Stealth AI -- engine stubs for the test harness.
--
-- Provides just enough of the PD2 Lua environment that the real modules and the
-- real hook bodies can be loaded and executed unmodified. Nothing here is
-- shipped behaviour; it exists so the tests exercise production code rather
-- than a reimplementation of it.

local M = {}

M.time = 0

-- ---------------------------------------------------------------------------
-- Engine globals PD2 adds to the standard library
-- ---------------------------------------------------------------------------

function math.clamp(v, lo, hi)
	if v < lo then
		return lo
	end

	if hi < v then
		return hi
	end

	return v
end

function math.lerp(a, b, t)
	return a + (b - a) * t
end

_G.Vector3 = function(x, y, z)
	return {
		x = x or 0,
		y = y or 0,
		z = z or 0
	}
end

_G.alive = function(u)
	return u ~= nil and u._dead ~= true
end

_G.AIAttentionObject = {
	REACT_IDLE = 1,
	REACT_CURIOUS = 3,
	REACT_SUSPICIOUS = 4,
	REACT_SCARED = 5,
	REACT_AIM = 6,
	REACT_ARREST = 7,
	REACT_COMBAT = 8,
	REACT_SPECIAL_ATTACK = 9,
	REACT_SHOOT = 10
}

_G.Network = {
	is_server = function()
		return M.is_server ~= false
	end
}

_G.TimerManager = {
	game = function()
		return {
			time = function()
				return M.time
			end
		}
	end
}

-- ---------------------------------------------------------------------------
-- Hooks: capture instead of patch, so tests can call bodies directly
-- ---------------------------------------------------------------------------

M.captured = {}

_G.Hooks = {
	PostHook = function(_, target, func_name, id, fn)
		M.captured[id] = fn
	end,
	PreHook = function(_, target, func_name, id, fn)
		M.captured[id] = fn
	end,
	Add = function(_, event, id, fn)
		M.captured[event .. ":" .. id] = fn
	end
}

setmetatable(_G.Hooks, {
	__index = function(t, k)
		return rawget(t, k)
	end
})

-- Hook target tables the production files reference at load time.
_G.CopLogicIdle = {}
_G.CopBrain = {}
_G.SecurityCamera = {}
_G.GroupAIStateBase = {}

-- ---------------------------------------------------------------------------
-- managers
-- ---------------------------------------------------------------------------

M.nav_seg_for_pos = function()
	return 1
end

M.special_objectives = {}
M.delayed_clbks = {}

local group_state = {
	_whisper = true,
	_police_called = false,
	_ecm = false
}

function group_state:whisper_mode()
	return self._whisper
end

function group_state:is_police_called()
	return self._police_called
end

function group_state:is_ecm_jammer_active()
	return self._ecm
end

function group_state:get_area_from_nav_seg_id(seg)
	return {
		nav_segs = {
			[seg] = true
		}
	}
end

function group_state:add_special_objective(id, desc)
	M.special_objectives[id] = desc
end

function group_state:remove_special_objective(id)
	M.special_objectives[id] = nil
end

function group_state:_upd_SO()
	return
end

M.group_state = group_state

_G.managers = {
	groupai = {
		state = function()
			return group_state
		end
	},
	navigation = {
		get_nav_seg_from_pos = function(_, pos)
			return M.nav_seg_for_pos(pos)
		end
	},
	enemy = {
		add_delayed_clbk = function(_, id, clbk, t)
			M.delayed_clbks[id] = {
				clbk = clbk,
				t = t
			}
		end,
		remove_delayed_clbk = function(_, id)
			M.delayed_clbks[id] = nil
		end,
		is_clbk_registered = function(_, id)
			return M.delayed_clbks[id] ~= nil
		end
	}
}

-- ---------------------------------------------------------------------------
-- Helpers used by the tests
-- ---------------------------------------------------------------------------

function M.reset()
	M.time = 0
	M.is_server = true
	M.special_objectives = {}
	M.delayed_clbks = {}
	group_state._whisper = true
	group_state._police_called = false
	group_state._ecm = false
	M.nav_seg_for_pos = function()
		return 1
	end
end

-- A minimal fake unit.
function M.unit(key)
	local u = {
		_key = key or "u1"
	}

	function u:key()
		return self._key
	end

	function u:movement()
		return {
			cool = function()
				return true
			end,
			m_pos = function()
				return Vector3(0, 0, 0)
			end
		}
	end

	function u:character_damage()
		return {
			dead = function()
				return false
			end
		}
	end

	function u:brain()
		return {
			objective = function()
				return u._objective
			end,
			set_objective = function(_, o)
				u._objective = o
			end,
			surrendered = function()
				return false
			end,
			converted = function()
				return false
			end
		}
	end

	return u
end

-- A minimal fake SecurityCamera instance.
function M.camera(key)
	return {
		_unit = M.unit(key or "cam1"),
		_suspicion = false,
		_alarm_sound = nil,
		_destroyed = false,
		_tape_loop_expired_clbk_id = nil,
		_tape_loop_restarting_t = nil,
		_detected_attention_objects = {}
	}
end

-- A detected-attention entry as seen by the camera hook.
function M.camera_contact(progress, x, y, z)
	return {
		uncover_progress = progress,
		handler = {
			get_detection_m_pos = function()
				return Vector3(x or 10, y or 20, z or 30)
			end
		}
	}
end

return M
