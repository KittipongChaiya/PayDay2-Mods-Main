-- Auto Loot Bots :: headless test support -- minimal PAYDAY 2 / LuaJIT stand-in
--
-- Provides just enough of the engine surface for the mod's *pure-logic* modules
-- to load and run outside the game, so their behaviour can be unit-tested. Only
-- deterministic, side-effect-free helpers are stubbed here; anything that would
-- require the live game (actual pathfinding, unit state) is injected per test.
--
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game exactly -- either a
-- native `luajit` or the bundled one via tests/run.py.

local M = { _root = ".", _log = {}, _time = 0 }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the ALB global with a clean namespace so a test group starts fresh.
function M.fresh_alb()
	_G.AutoLootBots = {}
	return _G.AutoLootBots
end

-- Load a mod module into the current ALB namespace and return whatever it does.
function M.load(rel)
	local chunk, err = loadfile(M.mod_file(rel))
	if not chunk then error("could not load " .. rel .. ": " .. tostring(err)) end
	return chunk()
end

-- Deterministic virtual clock (TimerManager:game():time()).
function M.set_time(t) M._time = t end

-- Captured lines written through the global log(); useful for assertions.
function M.log_lines() return M._log end
function M.clear_log() M._log = {} end

-- Install the global engine stand-ins. `opts.save_path` overrides where config
-- persistence writes (defaults to __ALB_SAVEPATH from the runner, else tests/tmp).
function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__ALB_SAVEPATH or (M._root .. "/tests/tmp/")

	-- Minimal vector math (used by nav/scoring in later phases).
	--
	-- Vector3 values are TAGGED with a private metatable so these stand-ins can
	-- enforce the same type contract the real Diesel engine does: the native
	-- mvector3.* bindings require Vector3 userdata and access-violate (CTD) on a
	-- plain Lua table. Without this tagging a {x,y,z} table is indistinguishable
	-- from a Vector3 here, which is exactly what let a real crash-on-hardware bug
	-- (nav stuck detection storing last_pos as a bare table) pass the suite.
	local VEC3_MT = { __name = "Vector3" }
	M._vec3_mt = VEC3_MT
	_G.Vector3 = function(x, y, z)
		return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VEC3_MT)
	end
	local function require_vec3(v, fn, argn)
		if type(v) ~= "table" or getmetatable(v) ~= VEC3_MT then
			error(string.format("mvector3.%s: arg #%d must be a Vector3, got %s",
				fn, argn, type(v)), 3)
		end
	end
	_G.mvector3 = _G.mvector3 or {}
	_G.mvector3.distance = function(a, b)
		require_vec3(a, "distance", 1)
		require_vec3(b, "distance", 2)
		local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
		return math.sqrt(dx * dx + dy * dy + dz * dz)
	end
	_G.mvector3.copy = function(v)
		require_vec3(v, "copy", 1)
		return _G.Vector3(v.x, v.y, v.z)
	end

	_G.alive = function(u)
		if not u then return false end
		if type(u) ~= "table" then
			error("alive: expected a unit-like object, got " .. type(u), 2)
		end
		return u._alive ~= false
	end

	_G.TimerManager = {
		game = function()
			return { time = function() return M._time end }
		end,
	}

	_G.Network = { is_server = function() return true end }

	-- Managers table is populated per test as needed.
	_G.managers = opts.managers or {}
end

-- True iff v is a Vector3 produced by the mock (tagged in install_engine). Lets
-- tests assert that a stored position is a real Vector3, not a bare {x,y,z}
-- table -- the exact distinction the real engine's native math enforces.
function M.is_vec3(v)
	return type(v) == "table" and M._vec3_mt ~= nil and getmetatable(v) == M._vec3_mt or false
end

--============================================================================
-- opaque engine keys
--============================================================================
-- `unit:key()` returns USERDATA in-engine (an Idstring). Userdata has no `<`
-- operator, so `table.sort` over raw keys raises "attempt to compare two
-- userdata values" -- and because manager ticks are pcall-guarded, the manager
-- then silently does nothing every scan while spamming the log. That has
-- happened once already, in the v5 teamwork layer, and was reported as a crash.
--
-- A plain string stand-in cannot reproduce it: strings sort fine. This returns an
-- object that behaves like an engine key -- usable as a table key, comparable by
-- identity, convertible with tostring(), and FATAL to compare with `<`.
--
-- Use it in any test whose module orders bots or resources. The correct pattern
-- being defended is: sort a `tostring(k)` projection, keep the raw key as the
-- map identity.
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

return M
