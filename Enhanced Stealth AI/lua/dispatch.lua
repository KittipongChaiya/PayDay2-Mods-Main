-- Enhanced Stealth AI -- investigation dispatch (E2) and response budget (E6).
--
-- Uses the vanilla special-objective pipeline exactly as mission scripts do:
--   GroupAIStateBase:add_special_objective            groupaistatebase.lua:2309
--   GroupAIStateBesiege:_upd_SO                       groupaistatebesiege.lua:173
--   GroupAIStateBase:_execute_so                      groupaistatebase.lua:2342
--
-- The SO loop is gated on `_ai_enabled` only, NOT on `_enemy_weapons_hot`
-- (groupaistatebesiege.lua:151-153), which is why this works during stealth.
--
-- Descriptor and objective shapes mirror ElementSpecialObjective:on_executed
-- (elementspecialobjective.lua:353-367) and :get_objective (:406-433).
--
-- SEPARATION OF CONCERNS: the Board holds evidence as flat scalars and never
-- touches an engine handle. This module holds the live handles, keyed by record
-- id, in its own _inflight table. That is what keeps the Board's anti-tracking
-- guarantee structural rather than aspirational.

local ESAI = _G.EnhancedStealthAI
local Profiles = ESAI.Profiles
local Board = ESAI.Board
local Log = ESAI.Log

local Dispatch = {}

ESAI.Dispatch = Dispatch

Dispatch._inflight = {}
Dispatch._so_counter = 0
Dispatch._ticking = false
Dispatch.TICK_CLBK_ID = "ESAI_tick"

-- ---------------------------------------------------------------------------
-- E6: post protection (pure, testable)
-- ---------------------------------------------------------------------------

-- Objective types we must never pull a guard away from. A guard on any of
-- these is doing something a mission script or the group AI asked for.
--
-- This matters more than it looks: on objective failure vanilla hands the unit
-- a bare `type = "free"` objective (groupaistatebase.lua:2281-2286) -- it does
-- NOT put the guard back on its original post. So pulling a scripted guard is
-- permanent. Only ever take guards who are already free.
Dispatch.PROTECTED_OBJECTIVE_TYPES = {
	security = true,
	guard = true,
	act = true,
	phalanx = true,
	sniper = true,
	follow = true,
	surrender = true,
	revive = true,
	hunt = true,
	defend_area = true
}

function Dispatch.objective_blocks_reassignment(objective_type, is_forced)
	if is_forced then
		return true
	end

	if objective_type == nil then
		return false
	end

	return Dispatch.PROTECTED_OBJECTIVE_TYPES[objective_type] == true
end

-- ---------------------------------------------------------------------------
-- Descriptor construction (pure, testable)
-- ---------------------------------------------------------------------------

-- `vec3_fn(x, y, z)` builds an engine vector. Injected so tests can run without
-- the engine.
function Dispatch.build_objective(record, profile, vec3_fn, area)
	return {
		-- "defend_area" + nav_seg is vanilla's own "go search over there"
		-- objective (elementspecialobjective.lua:482-484).
		type = "defend_area",
		nav_seg = record.nav_seg,
		area = area,
		pos = vec3_fn(record.pos_x, record.pos_y, record.pos_z),

		-- "ntl" keeps the guard COOL, so investigating never blows stealth
		-- by itself (coplogicidle.lua:527-533 -> set_cool(true)).
		stance = "ntl",
		pose = "stand",
		attitude = "avoid",
		haste = "walk",
		scan = true,

		-- Let the guard break off if something real happens en route.
		interrupt_dis = Profiles.SHARED.interrupt_dis,
		interrupt_health = 1,
		no_retreat = false,
		forced = false,

		-- Identity marker. Survives GroupAIStateBase.clone_objective, which
		-- deep_clones plain scalars (groupaistatebase.lua:5033).
		esai_id = record.id
	}
end

function Dispatch.build_descriptor(record, profile, vec3_fn, objective, verification_clbk, admin_clbk)
	return {
		objective = objective,
		base_chance = 1,
		chance_inc = 0,
		interval = Profiles.SHARED.so_poll_interval,
		search_dis_sq = profile.dispatch_radius * profile.dispatch_radius,
		search_pos = vec3_fn(record.pos_x, record.pos_y, record.pos_z),
		usage_amount = 1,
		AI_group = "enemies",
		repeatable = false,
		verification_clbk = verification_clbk,
		admin_clbk = admin_clbk
		-- `access` deliberately omitted: add_special_objective derives it from
		-- AI_group (groupaistatebase.lua:2330-2332).
	}
end

-- ---------------------------------------------------------------------------
-- Engine glue
-- ---------------------------------------------------------------------------

local function groupai()
	return managers and managers.groupai and managers.groupai:state()
end

local function game_t()
	return TimerManager:game():time()
end

-- E6 in force: only genuinely free guards may be pulled.
function Dispatch.verify_candidate(unit)
	if not alive(unit) then
		return false
	end

	local brain = unit:brain()
	local movement = unit:movement()

	if not brain or not movement then
		return false
	end

	-- Must still be in stealth posture. A hot guard has bigger problems.
	if not movement.cool or not movement:cool() then
		return false
	end

	if unit:character_damage() and unit:character_damage():dead() then
		return false
	end

	if brain.surrendered and brain:surrendered() then
		return false
	end

	if brain.converted and brain:converted() then
		return false
	end

	local objective = brain:objective()

	if objective and Dispatch.objective_blocks_reassignment(objective.type, objective.forced) then
		return false
	end

	return true
end

-- Shared entry point for every anomaly feeder (E3/E4/E5/X1).
--
-- Resolves the nav segment ONCE from the frozen evidence position, files the
-- record, and makes sure the tick is running. Returns the record or nil.
function Dispatch:file_at(source, x, y, z, observer_key)
	if not Board:is_armed() then
		return nil
	end

	local nav = managers and managers.navigation

	if not nav or not nav.get_nav_seg_from_pos then
		return nil
	end

	local ok, nav_seg = pcall(nav.get_nav_seg_from_pos, nav, Vector3(x, y, z))

	if not ok or type(nav_seg) ~= "number" then
		Log:debug("anomaly from %s dropped: unresolvable nav segment", tostring(source))

		return nil
	end

	local record = Board:file(source, x, y, z, nav_seg, observer_key, game_t())

	if record then
		self:start_ticking()
	end

	return record
end

-- Deferred filing, used by X1. Held in this module's own queue and processed by
-- the tick, so it is cancelled for free when the tick stops on alarm or on
-- whisper mode ending -- no stray callbacks can outlive stealth.
Dispatch._deferred = {}

function Dispatch:file_at_after(delay, source, x, y, z, observer_key)
	if not Board:is_armed() then
		return false
	end

	table.insert(self._deferred, {
		due_t = game_t() + delay,
		source = source,
		x = x,
		y = y,
		z = z,
		observer_key = observer_key
	})

	self:start_ticking()

	return true
end

function Dispatch:_process_deferred(t)
	local i = 1

	while i <= #self._deferred do
		local d = self._deferred[i]

		if d.due_t <= t then
			table.remove(self._deferred, i)

			self:file_at(d.source, d.x, d.y, d.z, d.observer_key)
		else
			i = i + 1
		end
	end
end

function Dispatch:_next_so_id()
	self._so_counter = self._so_counter + 1

	-- Namespaced so it can never collide with a mission element id or another
	-- mod's special objective.
	return "ESAI_" .. tostring(self._so_counter)
end

function Dispatch:try_dispatch(record, t)
	local gs = groupai()

	if not gs or not gs.add_special_objective then
		return false
	end

	local profile = ESAI.Config:profile()
	local area = gs.get_area_from_nav_seg_id and gs:get_area_from_nav_seg_id(record.nav_seg) or nil

	if not area then
		Log:debug("anomaly %d has no resolvable area for seg %s", record.id, tostring(record.nav_seg))

		Board:mark_spent(record)

		return false
	end

	local so_id = self:_next_so_id()
	local objective = Dispatch.build_objective(record, profile, Vector3, area)

	local function on_admin(unit)
		Dispatch:on_administered(so_id, unit)
	end

	local descriptor = Dispatch.build_descriptor(record, profile, Vector3, objective, Dispatch.verify_candidate, on_admin)

	self._inflight[record.id] = {
		so_id = so_id,
		objective = objective,
		unit = nil,
		record_id = record.id
	}

	gs:add_special_objective(so_id, descriptor)
	Board:mark_dispatched(record, so_id, t)

	Log:info("anomaly %d dispatched as %s (seg %d)", record.id, so_id, record.nav_seg)

	return true
end

function Dispatch:on_administered(so_id, unit)
	local record = Board:find_by_so_id(so_id)

	if not record then
		return
	end

	local inflight = self._inflight[record.id]

	if inflight then
		inflight.unit = unit
	end

	Board:mark_assigned(record, unit and unit:key() or "", game_t())

	-- usage_amount = 1 makes _upd_SO trash the SO itself, but removing it here
	-- too keeps the group AI table tidy if administration raced.
	local gs = groupai()

	if gs and gs.remove_special_objective then
		gs:remove_special_objective(so_id)
	end

	Log:info("anomaly %d taken by a guard; dwelling %ds", record.id, ESAI.Config:profile().investigate_dwell)
end

-- Releases the guard once it has had its look. Vanilla itself calls
-- set_objective(nil) in two places (groupaistatebase.lua:2265, :3319), so this
-- is a sanctioned transition, not a poke.
function Dispatch:_release(record)
	local inflight = self._inflight[record.id]

	self._inflight[record.id] = nil

	Board:mark_spent(record)

	if not inflight then
		return
	end

	local gs = groupai()

	if gs and gs.remove_special_objective and inflight.so_id then
		gs:remove_special_objective(inflight.so_id)
	end

	local unit = inflight.unit

	if not unit or not alive(unit) or not unit:brain() then
		return
	end

	local current = unit:brain():objective()

	-- Only clear if the guard is still on OUR objective. If something else
	-- reassigned it, leave well alone.
	if current and current.esai_id == record.id then
		unit:brain():set_objective(nil)

		Log:debug("anomaly %d complete; guard released", record.id)
	end
end

function Dispatch:cancel_all()
	local gs = groupai()

	for record_id, inflight in pairs(self._inflight) do
		if gs and gs.remove_special_objective and inflight.so_id then
			gs:remove_special_objective(inflight.so_id)
		end

		local unit = inflight.unit

		if unit and alive(unit) and unit:brain() then
			local current = unit:brain():objective()

			if current and current.esai_id == record_id then
				unit:brain():set_objective(nil)
			end
		end
	end

	self._inflight = {}
	self._deferred = {}
end

-- ---------------------------------------------------------------------------
-- Tick
-- ---------------------------------------------------------------------------

function Dispatch:tick()
	self._ticking = false

	if not Board:is_armed() then
		return
	end

	local gs = groupai()

	if not gs or not gs:whisper_mode() then
		return
	end

	local t = game_t()

	Board:sweep(t)
	self:_process_deferred(t)

	-- Dwell expiry.
	for _, record in ipairs(Board:records()) do
		if record.state == Board.STATE_DISPATCHED and record.assigned_key ~= "" and record.dwell_until <= t then
			self:_release(record)
		end
	end

	-- New dispatch, budget permitting.
	if Board:can_dispatch() then
		local record = Board:next_dispatchable(t)

		if record then
			self:try_dispatch(record, t)
		end
	end

	self:start_ticking()
end

function Dispatch:start_ticking()
	if self._ticking then
		return
	end

	if not managers or not managers.enemy then
		return
	end

	self._ticking = true

	managers.enemy:add_delayed_clbk(Dispatch.TICK_CLBK_ID, function()
		Dispatch:tick()
	end, game_t() + Profiles.SHARED.board_sweep_interval)
end

function Dispatch:stop_ticking()
	if managers and managers.enemy and managers.enemy.is_clbk_registered and managers.enemy:is_clbk_registered(Dispatch.TICK_CLBK_ID) then
		managers.enemy:remove_delayed_clbk(Dispatch.TICK_CLBK_ID)
	end

	self._ticking = false
end
