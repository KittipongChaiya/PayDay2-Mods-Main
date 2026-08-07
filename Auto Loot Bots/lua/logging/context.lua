-- Auto Loot Bots :: ambient log context
--
-- Supplies the fields a call site should never have to pass: what frame and scan
-- we are on, what the mission is doing, and what time it is. A call site names
-- only what is local to it -- the bot, the bag, the task -- and this module fills
-- in the rest.
--
-- The design constraint is that resolving mission state means asking a manager,
-- and a log line must never be expensive enough to think about. So the ambient
-- snapshot is rebuilt once per controller scan (refresh) and every record in
-- that scan reuses it. A record is therefore accurate to the scan, not to the
-- microsecond -- which is the right trade for a system whose whole purpose is to
-- be affordable enough to leave on.
--
-- Counters are deliberately monotonic across heists: rewinding them would make
-- two records claim the same frame and break any tool that sorts a log.
--
-- Every game-facing read is guarded, so a missing manager or an odd unit yields
-- a placeholder rather than an error inside a log call.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.log_context = ALB.log_context or {}
local C = ALB.log_context

C._frame = C._frame or 0
C._tick = C._tick or 0
C._mission = C._mission or L.NONE
C._ts = C._ts or "--:--:--"
C._game_t = C._game_t or 0
C._snapshot = C._snapshot or nil

--============================================================================
-- counters
--============================================================================
-- Incremented from the controller: on_frame every engine frame, on_tick every
-- throttled scan. Both are mod-side because PAYDAY 2 exposes no frame number of
-- its own -- so `frame` means "frames since this mod loaded", which is what the
-- documentation says it means.
function C:on_frame()
	self._frame = self._frame + 1
	self._snapshot = nil
end

function C:on_tick()
	self._tick = self._tick + 1
	self._snapshot = nil
end

function C:frame() return self._frame end
function C:tick() return self._tick end
function C:mission() return self._mission end

-- A heist ended. Mission state is now meaningless, but the counters keep running
-- so the log stays ordered across the whole session.
function C:on_heist_end()
	self._mission = L.NONE
	self._snapshot = nil
end

-- Full reset, used by the headless suite to get deterministic counters.
function C:reset()
	self._frame = 0
	self._tick = 0
	self._mission = L.NONE
	self._game_t = 0
	self._snapshot = nil
end

--============================================================================
-- mission state
--============================================================================
-- "stealth" / "loud", plus the escape state when mission analysis has one. Kept
-- to a single short token because it rides on every record.
local function read_mode()
	local mgrs = rawget(_G, "managers")
	if not mgrs or not mgrs.groupai then return nil end
	local ok, mode = pcall(function()
		local st = managers.groupai:state()
		if not st or not st.whisper_mode then return nil end
		return st:whisper_mode() and "stealth" or "loud"
	end)
	if not ok then return nil end
	return mode
end

local function read_escape()
	local ma = ALB.mission_analysis
	if not ma or type(ma.escape_state) ~= "function" then return nil end
	local ok, state = pcall(ma.escape_state, ma)
	if not ok or state == nil or state == "" then return nil end
	return tostring(state)
end

local function read_game_time()
	local tm = rawget(_G, "TimerManager")
	if not tm then return 0 end
	local ok, v = pcall(function() return TimerManager:game():time() end)
	return (ok and type(v) == "number") and v or 0
end

local function wall_clock()
	local o = rawget(_G, "os")
	if not o or type(o.date) ~= "function" then return "--:--:--" end
	local ok, stamp = pcall(o.date, "%H:%M:%S")
	if not ok or type(stamp) ~= "string" then return "--:--:--" end
	local ms = 0
	if type(o.clock) == "function" then
		local ok2, c = pcall(o.clock)
		if ok2 and type(c) == "number" then ms = math.floor((c % 1) * 1000) end
	end
	return string.format("%s.%03d", stamp, ms)
end

-- Re-read everything that changes over time. Called once per controller scan.
function C:refresh()
	local mode = read_mode()
	if mode then
		local escape = read_escape()
		self._mission = escape and (mode .. "/" .. escape) or mode
	else
		self._mission = L.NONE
	end
	self._game_t = read_game_time()
	self._ts = wall_clock()
	self._snapshot = nil
end

--============================================================================
-- ambient snapshot
--============================================================================
-- What logging/core.lua reads when building a record. Memoised per frame/tick so
-- a burst of records in one scan shares one table rather than allocating per line.
-- The timestamp is re-read each time because a scan can span visible wall time
-- and a log whose lines all claim the same millisecond is hard to reason about.
function C:ambient()
	local snap = self._snapshot
	if not snap then
		snap = {
			frame = self._frame,
			tick = self._tick,
			mission = self._mission,
			game_t = self._game_t,
			ts = self._ts,
		}
		self._snapshot = snap
	end
	snap.ts = wall_clock()
	return snap
end

--============================================================================
-- entity description
--============================================================================
-- These return plain strings, never unit handles. That is deliberate: the flight
-- recorder keeps records for the whole session, and retaining a unit would both
-- leak memory and keep dead units reachable across heists.

local function is_alive(u)
	if u == nil then return false end
	local a = rawget(_G, "alive")
	if not a then return true end
	local ok, res = pcall(a, u)
	return (ok and res) and true or false
end

-- "unit_77" or "unit_77(dallas)" when the character is identifiable.
function C.describe_bot(bot)
	if not is_alive(bot) then return L.NONE end
	local ok, key = pcall(function() return bot:key() end)
	if not ok or key == nil then return L.NONE end
	local id = tostring(key)
	local ok2, name = pcall(function()
		local base = bot.base and bot:base()
		return base and base._tweak_table
	end)
	if ok2 and name then id = id .. "(" .. tostring(name) .. ")" end
	return id
end

-- The bot's vanilla objective type plus our own phase tag when we set it, e.g.
-- "follow:pickup". This is the single most useful field when diagnosing "why is
-- the bot not doing what I assigned" -- it shows our intent and the game's state
-- side by side.
function C.describe_ai_state(bot)
	if not is_alive(bot) then return L.NONE end
	-- "could not read the state" and "read it, there is no objective" are different
	-- diagnoses, so they must not collapse to the same token: the first points at a
	-- malformed unit, the second at a genuinely idle bot.
	local ok, readable, obj = pcall(function()
		local brain = bot.brain and bot:brain()
		if not brain or not brain.objective then return false, nil end
		return true, brain:objective()
	end)
	if not ok or not readable then return L.NONE end
	if obj == nil then return "idle" end
	local kind = tostring(obj.type or "?")
	local phase = obj.alb_phase or (obj.alb_task and "task")
	if phase then return kind .. ":" .. tostring(phase) end
	return kind
end

-- Build a context table for a call site in one go:
--     L:debug(SUB.jobs, C.for_bot(bot, { bag = key }), "picked up")
-- `over` supplies the fields only the call site knows (task, bag, extra).
function C.for_bot(bot, over)
	local ctx = {
		bot = C.describe_bot(bot),
		ai_state = C.describe_ai_state(bot),
	}
	if over then
		for k, v in pairs(over) do ctx[k] = v end
	end
	return ctx
end
