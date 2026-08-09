-- Civilian Intelligence :: headless test support -- PAYDAY 2 / LuaJIT stand-in
--
-- Provides just enough of the engine surface for the mod's modules to load and run
-- outside the game. Only deterministic, side-effect-free helpers are stubbed here;
-- anything that would require the live game is injected per test.
--
-- Run under LuaJIT 2.1 (Lua 5.1 semantics) to match the game exactly -- either a
-- native `luajit` or the bundled one via tests/run.py.

local M = { _root = ".", _log = {}, _time = 0 }

function M.set_root(r) M._root = r end
function M.mod_file(rel) return M._root .. "/lua/" .. rel end

-- Replace the CI global with a clean namespace so a test group starts fresh.
function M.fresh_ci()
	_G.CivilianIntelligence = {}
	return _G.CivilianIntelligence
end

-- Load a mod module into the current CI namespace and return whatever it does.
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

-- Install the global engine stand-ins. `opts.save_path` overrides where settings
-- persistence writes (defaults to __CI_SAVEPATH from the runner, else tests/tmp).
function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	M._time = opts.time or 0
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__CI_SAVEPATH or (M._root .. "/tests/tmp/")

	_G.TimerManager = {
		game = function()
			return { time = function() return M._time end }
		end,
	}

	_G.Network = { is_server = function() return opts.is_server ~= false end }

	_G.Global = opts.global or { game_settings = { single_player = false } }

	-- Managers table is populated per test as needed.
	_G.managers = opts.managers or {}

	-- tweak_data is populated per test where one is needed.
	_G.tweak_data = opts.tweak_data or nil

	-- The BLT hook surface. Absent by default: modules must feature-detect it.
	_G.Hooks = opts.hooks or nil

	-- alive() is an engine global the mod uses to drop dead units. The stand-in
	-- honours an explicit `_dead` marker so a test can retire a unit mid-run.
	_G.alive = function(u) return u ~= nil and u._dead ~= true end
end

--============================================================================
-- BLT Hooks stand-in
--============================================================================
-- Records installed hooks and lets a test invoke them, so hook *bodies* can be
-- exercised headless without the game. `call(id, ...)` runs the registered body;
-- `installed(id)` reports whether installation happened at all (the mod must skip,
-- not throw, when a class or method is missing).
function M.make_hooks()
	local H = { _hooks = {}, _order = {} }

	local function add(kind)
		return function(_self, cls, method, id, fn)
			if type(cls) ~= "table" then error("Hooks: class must be a table", 2) end
			if type(cls[method]) ~= "function" then error("Hooks: no such method " .. tostring(method), 2) end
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
	function H.kind_of(id) return H._hooks[id] and H._hooks[id].kind end

	-- Invoke a registered hook body directly. Returns whatever the body returns.
	function H.call(id, ...)
		local h = H._hooks[id]
		if not h then error("no hook registered under id " .. tostring(id), 2) end
		return h.fn(...)
	end

	return H
end


--============================================================================
-- Civilian AI stand-ins
--============================================================================
-- A GroupAI state exposing only the three global facts the mod reads. Omit a field
-- to test what the mod does when the engine does not provide it.
function M.group_ai_state(opts)
	opts = opts or {}
	local s = {}
	if opts.police_called ~= nil then
		function s:is_police_called() return opts.police_called end
	end
	if opts.weapons_hot ~= nil then
		function s:enemy_weapons_hot() return opts.weapons_hot end
	end
	if opts.whisper ~= nil then
		function s:whisper_mode() return opts.whisper end
	end
	return s
end

-- A vanilla alert array: {type, epicenter, radius, filter, source_unit, head_pos}.
function M.alert(kind, pos, source)
	return { kind, pos, 200, 0, source }
end

-- One entry of data.detected_attention_objects, as CopLogicBase maintains it.
function M.attention(opts)
	opts = opts or {}
	return {
		u_key = opts.key or "att1",
		unit = opts.unit or { _dead = false },
		identified = opts.identified ~= false,
		verified = opts.verified ~= false,
		reaction = opts.reaction or 6, -- AIAttentionObject.REACT_SCARED
		dis = opts.dis or 500,
		m_pos = opts.pos or { 1, 2, 3 },
	}
end

-- A civilian brain's logic data, as CivilianBrain._logic_data holds it.
function M.logic_data(opts)
	opts = opts or {}
	return {
		key = opts.key or "u1",
		-- `false` means ABSENT, so a test can express a civilian with no unit or no
		-- character tweak. A plain `or` fallback would make that inexpressible.
		unit = opts.unit ~= false and (opts.unit or { _dead = false }) or nil,
		t = opts.t or 0,
		is_tied = opts.is_tied or nil,
		objective = opts.objective,
		char_tweak = opts.char_tweak ~= false
			and (opts.char_tweak or { intimidateable = true, calls_in = true }) or nil,
		attention_obj = opts.attention_obj,
		detected_attention_objects = opts.detected or {},
		internal_data = opts.internal_data or {},
	}
end

return M
