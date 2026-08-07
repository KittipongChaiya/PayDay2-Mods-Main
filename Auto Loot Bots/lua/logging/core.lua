-- Auto Loot Bots :: structured logging core (v4.1 diagnostics)
--
-- The mod's observation layer. Every subsystem reports through here; this module
-- decides whether a report is wanted, turns it into a structured record, and hands
-- that record to the attached sinks (console / ring buffer / file / JSON).
--
-- Three properties this module exists to guarantee:
--
--  1. IT NEVER CHANGES BEHAVIOUR. A log call is a statement with no return value
--     anyone reads, it swallows its own errors, and a failing sink is detached
--     rather than allowed to propagate. Nothing downstream of a log call can
--     observe whether logging happened.
--
--  2. IT IS FREE WHEN OFF. The level+subsystem decision is precomputed into a
--     gate table, so a suppressed call costs one field read, one table index and
--     a boolean test -- no closure, no allocation, no string work. The message is
--     formatted only *after* the gate passes, which is why every call site passes
--     `fmt, ...` instead of a pre-concatenated string.
--
--  3. IT KEEPS FAITH WITH SAVED SETTINGS. The numeric level constants are frozen:
--     users have `log_level=N` persisted in auto_loot_bots.txt from earlier
--     versions, so TRACE was added *above* DEBUG rather than renumbering. Never
--     reorder these.
--
-- Pure Lua with no engine dependency beyond the optional globals it feature-tests,
-- so it loads and runs under the headless test harness.

local ALB = _G.AutoLootBots

ALB.logger = ALB.logger or {}
local L = ALB.logger

--============================================================================
-- levels
--============================================================================
-- FROZEN VALUES -- see property 3 above. Additions go above TRACE, never between.
L.OFF = 0
L.ERROR = 1
L.WARN = 2
L.INFO = 3
L.DEBUG = 4
L.TRACE = 5

L.LEVEL_NAME = {
	[L.ERROR] = "ERROR",
	[L.WARN] = "WARN",
	[L.INFO] = "INFO",
	[L.DEBUG] = "DEBUG",
	[L.TRACE] = "TRACE",
}

-- Name -> value, for parsing a level out of a settings string or a debug command.
L.LEVEL_VALUE = {}
for value, name in pairs(L.LEVEL_NAME) do L.LEVEL_VALUE[name] = value end

L.MIN_LEVEL, L.MAX_LEVEL = L.ERROR, L.TRACE

--============================================================================
-- subsystems
--============================================================================
-- One id per instrumented area of the mod. Ids are plain strings equal to their
-- key, so a record can carry `sub` directly and the settings filter is a simple
-- name match. Registering an id here is what makes it selectable in the
-- `log_subsystems` filter; logging under an unregistered id still works (it is
-- just never listed in the menu).
L.SUB = {}
L.SUB_LIST = {
	"boot",         -- module loading, version, mod path
	"config",       -- settings load/save/set/reload, save-file compatibility
	"controller",   -- activation, deactivation, scan phases, host gating
	"mission",      -- mission analysis, objectives, escape state, stealth/loud
	"loot",         -- bag discovery and filtering
	"reservation",  -- bag<->bot reservation table, congestion
	"scheduler",    -- scoring, assignment, deferral, failover
	"jobs",         -- loot job state machine: pickup, carry, deliver, deposit
	"nav",          -- pathfinding requests, nav/route caches, stuck detection
	"delivery",     -- moving targets, redistribution, staging, relay
	"tasks",        -- generalised task registry and instance lifecycle
	"drills",       -- drill repair task type
	"ecm",          -- ECM placement and chaining task type
	"behavior",     -- utility-AI role selection
	"threat",       -- danger map
	"world",        -- v5 world model: the fused per-scan mission snapshot
	"rng",          -- v5 seeded random source (per-heist seed, per-bot streams)
	"intel",        -- v5 situational awareness: influence map, visibility, intent
	"combat",       -- combat interruptions and combat-assist behaviours
	"priorities",   -- suspension and resumption (revive priority)
	"sync",         -- host-only network synchronisation
	"events",       -- event bus dispatch
	"registry",     -- manager lifecycle
	"hooks",        -- vanilla engine hook installation and callbacks
	"perf",         -- profiling, timing, memory
	"watchdog",     -- derived warnings
	"cmd",          -- developer debug commands
	"misc",         -- uncategorised (legacy ALB.log calls that named no category)
}
for _, id in ipairs(L.SUB_LIST) do L.SUB[id] = id end

--============================================================================
-- state
--============================================================================
L.enabled = false          -- false when log_level is OFF: the hard-off fast path
L._level = L.INFO
L._filter = nil            -- nil = every subsystem; else a set of admitted ids
L._sinks = L._sinks or {}  -- ordered list of { name =, fn =, fails = }
L._byname = L._byname or {}

-- How many consecutive failures a sink gets before it is detached for the
-- session. A sink that throws every frame would otherwise burn CPU forever.
L.SINK_FAILURE_LIMIT = 3

-- Placeholder for a record field the caller did not supply. A fixed-width-ish
-- token keeps the text log readable and keeps JSON records uniformly shaped.
L.NONE = "-"

--============================================================================
-- the gate
--============================================================================
-- _gate[sub][level] -> boolean. Rows are built lazily per subsystem and cached,
-- so an unregistered subsystem id works without a lookup miss on every call, and
-- configure() throws the whole table away rather than mutating rows in place.
local gate_mt = {
	__index = function(t, sub)
		local row = L:_build_row(sub)
		rawset(t, sub, row)
		return row
	end,
}

L._gate = setmetatable({}, gate_mt)

function L:_build_row(sub)
	local admitted = (self._filter == nil) or (self._filter[sub] == true)
	local row = {}
	for lvl = L.MIN_LEVEL, L.MAX_LEVEL do
		row[lvl] = (self.enabled and admitted and lvl <= self._level) and true or false
	end
	return row
end

-- Parse "nav, jobs , scheduler" into a set. Returns nil for an empty/absent
-- filter, which means "admit everything" (the cheaper and far more common case).
local function parse_filter(spec)
	if type(spec) ~= "string" then return nil end
	local set, any = {}, false
	for name in spec:gmatch("[^,]+") do
		local id = name:match("^%s*(.-)%s*$")
		if id ~= "" then
			set[id] = true
			any = true
		end
	end
	return any and set or nil
end

-- Re-read the live settings and rebuild the gate. Cheap and idempotent; called at
-- load, and again from the `settings_changed` event so menu edits apply at once.
function L:configure()
	local s = ALB.settings
	local level = (s and tonumber(s.log_level)) or L.INFO
	if level < L.OFF then level = L.OFF end
	if level > L.MAX_LEVEL then level = L.MAX_LEVEL end
	self._level = level
	self.enabled = level > L.OFF
	self._filter = parse_filter(s and s.log_subsystems)
	self._gate = setmetatable({}, gate_mt)
	return self.enabled
end

-- Would a call at (sub, lvl) be emitted? Exposed for hot paths that want to skip
-- building an argument list, e.g. a per-bag loop that would otherwise stringify
-- keys just to hand them to a suppressed call.
function L:on(sub, lvl)
	if not self.enabled then return false end
	return self._gate[sub][lvl] and true or false
end

function L:level() return self._level end

--============================================================================
-- sinks
--============================================================================
-- A sink is `fn(record)`. It must not throw; if it does, it is retried up to
-- SINK_FAILURE_LIMIT times and then detached with a single console line.
function L:add_sink(name, fn)
	if type(name) ~= "string" or name == "" or type(fn) ~= "function" then return false end
	self:remove_sink(name)
	local sink = { name = name, fn = fn, fails = 0 }
	self._sinks[#self._sinks + 1] = sink
	self._byname[name] = sink
	return true
end

function L:remove_sink(name)
	if not self._byname[name] then return false end
	for i, s in ipairs(self._sinks) do
		if s.name == name then
			table.remove(self._sinks, i)
			break
		end
	end
	self._byname[name] = nil
	return true
end

function L:has_sink(name) return self._byname[name] ~= nil end

function L:sink_names()
	local out = {}
	for i, s in ipairs(self._sinks) do out[i] = s.name end
	return out
end

-- Drop every sink (teardown / tests). Does not change the gate.
function L:clear_sinks()
	self._sinks = {}
	self._byname = {}
end

--============================================================================
-- dispatch
--============================================================================
-- Ambient fields (time, frame, tick, mission state) come from the context
-- provider when it is loaded. Before that -- during early boot, and in the
-- headless suite -- we fall back to a self-contained snapshot so a record is
-- always fully populated and never nil-holed.
local function ambient()
	local ctxp = ALB.log_context
	if ctxp and ctxp.ambient then
		local ok, a = pcall(ctxp.ambient, ctxp)
		if ok and type(a) == "table" then return a end
	end
	return nil
end

local function clock_ms()
	local c = rawget(_G, "os") and os.clock
	if not c then return 0 end
	local ok, v = pcall(c)
	if not ok or type(v) ~= "number" then return 0 end
	return math.floor((v % 1) * 1000)
end

local function wall_clock()
	local d = rawget(_G, "os") and os.date
	if not d then return "--:--:--" end
	local ok, v = pcall(d, "%H:%M:%S")
	if not ok or type(v) ~= "string" then return "--:--:--" end
	return string.format("%s.%03d", v, clock_ms())
end

local function game_time()
	local tm = rawget(_G, "TimerManager")
	if not tm then return 0 end
	local ok, v = pcall(function() return TimerManager:game():time() end)
	return (ok and type(v) == "number") and v or 0
end

-- Format past the gate. With no varargs the format string is the message (so a
-- literal `%` in a plain message can never blow up); with varargs a failed
-- string.format degrades to the raw format string rather than throwing.
local function build_message(fmt, n, ...)
	if n == 0 then return tostring(fmt) end
	local ok, msg = pcall(string.format, fmt, ...)
	if ok then return msg end
	return tostring(fmt)
end

function L:_dispatch(lvl, sub, ctx, fmt, ...)
	local a = ambient()
	local rec = {
		ts = a and a.ts or wall_clock(),
		game_t = a and a.game_t or game_time(),
		frame = a and a.frame or 0,
		tick = a and a.tick or 0,
		mission = a and a.mission or L.NONE,
		sub = sub,
		lvl = lvl,
		lvl_name = L.LEVEL_NAME[lvl] or tostring(lvl),
		bot = (ctx and ctx.bot) or L.NONE,
		ai_state = (ctx and ctx.ai_state) or L.NONE,
		task = (ctx and ctx.task) or L.NONE,
		bag = (ctx and ctx.bag) or L.NONE,
		msg = build_message(fmt, select("#", ...), ...),
	}
	if ctx then
		if ctx.extra then rec.extra = ctx.extra end
		-- Pre-formatted console line from the lua/log.lua compatibility facade;
		-- the console sink writes it verbatim so historical output is unchanged.
		if ctx.legacy then rec.legacy = ctx.legacy end
	end
	self:_to_sinks(rec)
	return rec
end

-- Deliver to every sink, guarded. Iterates backwards so detaching a failed sink
-- mid-loop cannot skip the next one.
function L:_to_sinks(rec)
	local sinks = self._sinks
	for i = #sinks, 1, -1 do
		local s = sinks[i]
		local ok = pcall(s.fn, rec)
		if ok then
			s.fails = 0
		else
			s.fails = s.fails + 1
			if s.fails >= L.SINK_FAILURE_LIMIT then
				self:remove_sink(s.name)
				-- Report via the raw engine log: the sink layer is what just failed,
				-- so routing this through _to_sinks would risk recursing into it.
				local raw = rawget(_G, "log")
				if raw then
					raw("[Auto Loot Bots] ERROR: log sink '" .. tostring(s.name) ..
						"' failed " .. L.SINK_FAILURE_LIMIT .. " times and was detached")
				end
			end
		end
	end
end

--============================================================================
-- level methods
--============================================================================
-- Generated so every level shares one gate shape. Signature:
--   L:<level>(subsystem, ctx | nil, format, ...)
-- `ctx` carries the per-entity fields (bot, ai_state, task, bag, extra); ambient
-- fields are filled in by the dispatcher. Returns nothing a caller should branch
-- on -- by design, so instrumentation can never influence control flow.
local function level_method(lvl)
	return function(self, sub, ctx, fmt, ...)
		if not self.enabled then return end
		if not self._gate[sub][lvl] then return end
		self:_dispatch(lvl, sub, ctx, fmt, ...)
	end
end

L.error = level_method(L.ERROR)
L.warn = level_method(L.WARN)
L.info = level_method(L.INFO)
L.debug = level_method(L.DEBUG)
L.trace = level_method(L.TRACE)

--============================================================================
-- default console sink
--============================================================================
-- The mod has always written to the SuperBLT `log()` global, so the console sink
-- is built in here rather than being an optional extra -- it is the behaviour a
-- user already has. logging/sinks.lua replaces it with the formatter-backed
-- version (add_sink is replace-by-name), and adds the ring/file/JSON sinks.
--
-- `rec.legacy` is the pre-formatted line produced by the lua/log.lua facade. When
-- present it is written verbatim, which is what keeps the historical call sites
-- byte-identical while new structured call sites get the rich format.
local function basic_console(rec)
	local raw = rawget(_G, "log")
	if not raw then return end
	if rec.legacy then
		raw(rec.legacy)
		return
	end
	raw(string.format("[Auto Loot Bots] %s %-5s %-11s %s",
		rec.ts, rec.lvl_name, rec.sub, rec.msg))
end

L:add_sink("console", basic_console)

-- Seed the gate from whatever settings exist at load time. config.lua re-runs
-- this once the saved settings are in, and again on every settings change.
L:configure()
