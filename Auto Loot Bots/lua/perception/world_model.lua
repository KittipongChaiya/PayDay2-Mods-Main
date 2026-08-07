-- Auto Loot Bots :: world model (v5 perception)
--
-- v4 grew a decision layer per subsystem, and each one re-read the mission for
-- itself: the behaviour manager built its own context, the coordinator built a
-- smaller one, the threat manager scanned enemies, mission analysis tracked the
-- escape. That meant the same question ("are we loud?", "who is down?") was asked
-- several times per scan, and -- worse -- could be answered DIFFERENTLY in the
-- same scan, because each caller had its own guards and fallbacks.
--
-- v5 answers it once. Every scan this manager fuses the mission into a single
-- snapshot: mode, threat, team rosters, loot progression, escape state, nav
-- readiness. Everything downstream (intent, planning, arbitration, teamwork,
-- combat) reads that one snapshot, so the whole brain reasons over a consistent
-- picture and the cost is paid once.
--
-- SHAPE OF THE CONTRACT
--   * `build(raw)` is pure: raw table in, snapshot out, no engine access. That is
--     what makes the v5 decision layers unit-testable headless.
--   * `_gather()` is the only part that touches the game, and every read in it is
--     individually guarded. A missing or throwing accessor contributes its safe
--     default; it never aborts the gather. The worst case is an empty snapshot
--     ("not in a heist, nothing known"), which every consumer already handles.
--   * The snapshot is REBUILT each scan and handed out by reference. Treat it as
--     read-only -- a stray write is discarded on the next scan rather than
--     corrupting anything, but consumers should not rely on that.
--
-- ORDERING. Registration order is tick order (see init.lua), and this manager is
-- registered after mission_analysis and threat so it reads their fresh values,
-- and before the coordinator and behaviour manager so they read this one's. That
-- load-order placement is the only thing enforcing it; moving the line moves the
-- guarantee.
--
-- Read-only: it issues no objective and mutates no game state, so it is on by
-- default.

local ALB = _G.AutoLootBots

ALB.world_model = ALB.world_model or (ALB.Manager and ALB.Manager.new("world_model"))
	or { name = "world_model", enabled = true }
local WM = ALB.world_model

WM._snap = WM._snap or nil

--============================================================================
-- pure construction (headless-testable; no engine access below this banner)
--============================================================================

-- Are we in a loud heist?
--
-- Deliberately mirrors ALB:is_enabled_for_mode (config.lua) case for case, so the
-- mod's gate and its world model can never disagree about the mode:
--   * no group AI state at all  -> not in a heist, so not loud
--   * a whisper_mode accessor   -> loud is its inverse
--   * a state but no accessor   -> treat as loud (the alarm case)
--
-- Note the explicit `not`: `x and false or true` always evaluates to true in Lua,
-- which is the classic way to get this exact function silently wrong.
function WM.derive_loud(raw)
	if not raw.in_heist then return false end
	if raw.whisper ~= nil then return not raw.whisper end
	return true
end

local EMPTY = {}

-- Build the snapshot from gathered raw values. Every field has a defined default,
-- so a partial gather (the failure case) still yields a fully-formed snapshot and
-- no consumer needs a nil check.
function WM.build(raw)
	raw = raw or EMPTY
	local in_heist = raw.in_heist and true or false
	local loud = WM.derive_loud(raw)
	local loose = raw.loose or 0
	local allies = raw.allies or EMPTY
	local bots = raw.bots or EMPTY
	local downed = raw.downed or EMPTY

	return {
		t = raw.t or 0,
		in_heist = in_heist,
		loud = loud,
		-- A single readable name for the mode, so consumers branch on one value
		-- rather than re-deriving stealth from `in_heist and not loud`.
		mode = (not in_heist) and "idle" or (loud and "loud" or "stealth"),

		threat = {
			level = raw.threat_level or "safe",
			intensity = raw.threat_intensity or 0,
		},

		team = {
			allies = allies,                     -- every live criminal (players + bots)
			players = raw.players or EMPTY,      -- human-controlled only
			bots = bots,                         -- AI teammates only
			downed = downed,                     -- needing a revive
			available = raw.available or EMPTY,  -- bots free to take new work
			carrying = raw.carrying or EMPTY,    -- bots holding a bag
			bot_count = #bots,
			downed_count = #downed,
		},

		loot = {
			loose = loose,
			has_work = loose > 0,
		},

		escape = raw.escape or { available = false, kinds = EMPTY },
		nav_ready = raw.nav_ready and true or false,
		dests = raw.dests or 0,
	}
end

-- The snapshot handed out before the first tick, while disabled, and after a
-- heist ends. Consumers get the same shape in every case.
function WM.empty(t)
	return WM.build({ t = t or 0 })
end

--============================================================================
-- gathering (the only engine-touching code; each read guarded independently)
--============================================================================

-- Run `fn` and return its value, or `fallback` if it errors or the API is absent.
-- One helper for every read below, so no single accessor can abort the gather.
local function safe(fn, fallback)
	local ok, res = pcall(fn)
	if ok and res ~= nil then return res end
	return fallback
end

-- Live criminal rosters, split into allies (everyone), players and AI bots. Read
-- through one group-AI lookup so the three lists are guaranteed consistent with
-- each other -- the thing that separate per-subsystem gathering could not promise.
function WM._rosters(gs)
	local out = { allies = {}, players = {}, bots = {} }
	if not gs then return out end
	local is_alive = ALB.util and ALB.util.is_alive
	local function collect(accessor, into)
		if type(accessor) ~= "function" then return end
		local list = safe(function() return accessor(gs) end, nil)
		if type(list) ~= "table" then return end
		for _, entry in pairs(list) do
			local u = entry and entry.unit
			if u and (not is_alive or is_alive(u)) then into[#into + 1] = u end
		end
	end
	collect(gs.all_char_criminals, out.allies)
	collect(gs.all_player_criminals, out.players)
	collect(gs.all_AI_criminals, out.bots)
	return out
end

-- Read the mission into a raw table for `build`. Never raises.
function WM:_gather(t)
	local raw = { t = t or 0 }

	local m = rawget(_G, "managers")
	local gs = safe(function()
		local gm = m and m.groupai
		return gm and gm.state and gm:state() or nil
	end, nil)

	raw.in_heist = gs ~= nil
	if gs and type(gs.whisper_mode) == "function" then
		raw.whisper = safe(function() return gs:whisper_mode() and true or false end, nil)
	end

	local rosters = WM._rosters(gs)
	raw.allies, raw.players, raw.bots = rosters.allies, rosters.players, rosters.bots

	raw.downed = safe(function()
		return ALB.priorities and ALB.priorities:downed_allies()
	end, {})
	raw.available = safe(function()
		return ALB.bots and ALB.bots.available()
	end, {})
	raw.carrying = safe(function()
		return ALB.bots and ALB.bots.carrying_bots()
	end, {})

	raw.loose = safe(function()
		local list = ALB.bags and ALB.bags.find_loose()
		return list and #list
	end, 0)

	-- v5.7: read through the danger authority rather than the threat manager
	-- directly. The snapshot is what mission planning and arbitration compare their
	-- "high" tests against, so if anything in the mod is going to define the level,
	-- it has to be the same thing that defines it for everyone else.
	raw.threat_level = safe(function()
		return ALB.danger and ALB.danger.level()
	end, "safe")
	raw.threat_intensity = safe(function()
		return ALB.danger and ALB.danger.intensity()
	end, 0)

	raw.escape = safe(function()
		return ALB.mission_analysis and ALB.mission_analysis:escape_state()
	end, nil)
	raw.dests = safe(function()
		local list = ALB.mission_analysis and ALB.mission_analysis:current()
		return list and #list
	end, 0)

	raw.nav_ready = safe(function()
		return ALB.nav and ALB.nav.ready()
	end, false)

	return raw
end

--============================================================================
-- manager lifecycle + queries
--============================================================================

-- Drop the snapshot and the published fact. Called when the layer is switched
-- off and at heist teardown, so no consumer can read a stale mission.
function WM:_clear()
	self._snap = nil
	if ALB.blackboard then ALB.blackboard:clear("world") end
end

function WM:tick(t)
	if not (ALB.settings and ALB.settings.world_model) then
		if self._snap then self:_clear() end
		return
	end
	-- _gather guards every read individually and is not supposed to raise; this
	-- outer pcall is the backstop that keeps a snapshot flowing even if it does.
	local ok, raw = pcall(self._gather, self, t)
	if not ok then
		ALB.logger:warn(ALB.logger.SUB.world, nil, "gather failed: %s", tostring(raw))
		raw = { t = t }
	end
	local snap = WM.build(raw)
	self._snap = snap
	if ALB.blackboard then ALB.blackboard:set("world", snap) end
	return snap
end

-- The current snapshot. Always a valid snapshot, never nil, so consumers can read
-- it unconditionally -- including before the first tick and while disabled.
function WM:snapshot()
	return self._snap or WM.empty()
end

function WM:on_start() self:_clear() end
function WM:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(WM)
end

return WM
