-- Dynamic Negotiation System :: headless test support -- PAYDAY 2 / LuaJIT stand-in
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

-- Replace the DNS global with a clean namespace so a test group starts fresh.
function M.fresh_dns()
	_G.DynamicNegotiation = {}
	return _G.DynamicNegotiation
end

-- Load a mod module into the current DNS namespace and return whatever it does.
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
-- persistence writes (defaults to __DNS_SAVEPATH from the runner, else tests/tmp).
function M.install_engine(opts)
	opts = opts or {}
	M._log = {}
	M._time = opts.time or 0
	_G.log = function(msg) M._log[#M._log + 1] = tostring(msg) end

	_G.SavePath = opts.save_path or _G.__DNS_SAVEPATH or (M._root .. "/tests/tmp/")

	_G.TimerManager = {
		game = function()
			return { time = function() return M._time end }
		end,
	}

	_G.Network = { is_server = function() return opts.is_server ~= false end }

	_G.Global = opts.global or { game_settings = { single_player = false } }

	-- Managers table is populated per test as needed.
	_G.managers = opts.managers or {}

	-- tweak_data is populated per test by M.group_ai_tweak() where a test needs it.
	_G.tweak_data = opts.tweak_data or nil

	-- The BLT hook surface. Absent by default: modules must feature-detect it.
	_G.Hooks = opts.hooks or nil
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

	-- Invoke a registered hook body directly. Returns whatever the body returns.
	function H.call(id, ...)
		local h = H._hooks[id]
		if not h then error("no hook registered under id " .. tostring(id), 2) end
		return h.fn(...)
	end

	return H
end

--============================================================================
-- GroupAI / Trade manager stand-ins
--============================================================================
-- A GroupAI state with the accessors the mod reads. `opts` overrides any field;
-- omit a field to test the mod's behaviour when the engine does not provide it.
function M.group_ai_state(opts)
	opts = opts or {}
	local s = {
		_t = opts.t or M._time,
		_hostage_headcount = opts.hostages or 0,
		_police_hostage_headcount = opts.police_hostages or 0,
		_converted = opts.converted or {},
		_difficulty_point_index = opts.difficulty_point_index or 1,
		_difficulty_ramp = opts.difficulty_ramp or 0,
		-- Stated explicitly rather than left absent. The mod reads _difficulty_value,
		-- and an absent field now means "hardest" (relief fails closed), so a fixture
		-- that simply omitted it was silently running every test at the easiest
		-- setting -- and would silently change the meaning of every leverage
		-- assertion the day that fallback moved. Tests about difficulty scaling set
		-- this themselves; the rest want it out of the way.
		_difficulty_value = opts.difficulty or 0,
		_assault_number = opts.assault_number or 0,
		_downs_during_assault = opts.downs or 0,
		_drama_data = { zone = opts.drama_zone or "low", amount = opts.drama_amount or 0 },
		_hunt_mode = opts.hunt_mode or nil,
		_wave_mode = opts.wave_mode or "besiege",
		_whisper_mode = opts.whisper_mode or false,
		_task_data = opts.task_data or {
			assault = { disabled = opts.assault_disabled or nil, is_first = true },
			regroup = {},
			recon = { next_dispatch_t = 0, tasks = {} },
			reenforce = { next_dispatch_t = 0, tasks = {} },
		},
		_tweak_data = opts.tweak_data or M.group_ai_tweak(),
	}

	function s:hostage_count() return self._hostage_headcount end
	function s:police_hostage_count() return self._police_hostage_headcount end
	function s:all_converted_enemies() return self._converted end
	function s:whisper_mode() return self._whisper_mode end
	function s:is_ai_trade_possible() return opts.ai_trade_possible or false end
	function s:get_assault_number() return self._assault_number end

	return s
end

-- The `besiege` sub-table of tweak_data.group_ai, with the leaf arrays the mod
-- reads. Values match vanilla Overkill so a test asserting "unchanged" is real.
function M.group_ai_tweak()
	return {
		assault = {
			anticipation_duration = { { 30, 1 }, { 30, 1 }, { 45, 0.5 } },
			build_duration = 35,
			sustain_duration_min = { 40, 120, 160 },
			sustain_duration_max = { 40, 120, 160 },
			fade_duration = 5,
			delay = { 30, 20, 10 },
			hostage_hesitation_delay = { 30, 30, 30 },
			force = { 14, 16, 17 },
			force_pool = { 150, 175, 225 },
		},
	}
end

-- A TradeManager with the accessors and the one mutator the mod uses. Records
-- every set_trade_countdown call so a test can assert the mod does not spam it.
function M.trade_manager(opts)
	opts = opts or {}
	local tm = {
		_criminals_to_respawn = opts.queue or {},
		_trade_countdown = opts.trade_countdown ~= false,
		countdown_calls = {},
	}

	function tm:num_in_trade_queue() return #self._criminals_to_respawn end
	function tm:is_trading() return opts.is_trading or false end
	function tm:set_trade_countdown(enabled)
		self._trade_countdown = enabled
		self.countdown_calls[#self.countdown_calls + 1] = enabled
	end

	return tm
end

return M
