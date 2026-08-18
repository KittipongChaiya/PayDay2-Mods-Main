-- Enhanced Stealth AI -- H7 (whisper mode lifecycle), H8 (alarm lifecycle),
-- and X1 (missed check-in, EXPERIMENTAL, default OFF).

dofile(ModPath .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI or not ESAI.enabled then
	return
end

local Board = ESAI.Board
local Config = ESAI.Config
local Dispatch = ESAI.Dispatch
local Profiles = ESAI.Profiles
local Log = ESAI.Log

local function is_host()
	return Network and Network:is_server()
end

-- ---------------------------------------------------------------------------
-- H7: whisper mode lifecycle
-- ---------------------------------------------------------------------------

-- Special objectives are administered by GroupAIStateBesiege:_upd_SO
-- (groupaistatebesiege.lua:173), reached from _upd_police_activity (:152). The
-- base class does not implement it, so a heist running GroupAIStateEmpty has no
-- SO pipeline and this mod must stay out of the way.
local function so_pipeline_available(gs)
	return type(gs._upd_SO) == "function"
end

Hooks:PostHook(GroupAIStateBase, "set_whisper_mode", "ESAI_GroupAIState_set_whisper_mode", function(self, enabled)
	if not is_host() then
		return
	end

	if not enabled then
		Dispatch:stop_ticking()
		Dispatch:cancel_all()
		Board:disarm()

		return
	end

	if not so_pipeline_available(self) then
		Log:warn("group AI state has no _upd_SO; investigation dispatch disabled for this level")
		Board:disarm()

		return
	end

	Board:arm()
	Dispatch:start_ticking()
end)

-- ---------------------------------------------------------------------------
-- H8: alarm lifecycle
-- ---------------------------------------------------------------------------

-- Stealth is over. Every pending investigation is moot, and any guard still
-- walking to an anomaly is released back to the group AI immediately.
Hooks:PostHook(GroupAIStateBase, "on_police_called", "ESAI_GroupAIState_on_police_called", function()
	if not is_host() then
		return
	end

	if Board:is_armed() then
		Log:info("alarm raised; standing down")
	end

	Dispatch:stop_ticking()
	Dispatch:cancel_all()
	Board:disarm()
end)

-- ---------------------------------------------------------------------------
-- X1: missed check-in -- EXPERIMENTAL, DEFAULT OFF (plan r2 §2.3)
-- ---------------------------------------------------------------------------

-- The source does NOT let us reliably distinguish a player-caused removal from
-- a scripted one. Every safeguard below exists because of a specific vanilla
-- code path that would otherwise produce a false anomaly:
--
--   scripted despawn / mission cleanup   elementspawnenemydummy.lua:90,178,205
--   objective replacement mid-life       groupaistatebase.lua:2403
--   legitimate relocation                coplogicidle.lua:1029
--   lifecycle unregistration             groupaistatebesiege.lua:126-142
--   conversion to criminal (Joker)       copbrain.lua:1144
--
-- Until a reliable discriminator is proven in source, this stays OFF.

local X1_DELAY = 20
local X1_BULK_WINDOW = 1.0

local x1_recent_removals = {}

local function x1_bulk_removal(t)
	-- Safeguard 5: two or more removals inside one second means a script is
	-- clearing units, not a player working.
	local i = 1

	while i <= #x1_recent_removals do
		if X1_BULK_WINDOW < t - x1_recent_removals[i] then
			table.remove(x1_recent_removals, i)
		else
			i = i + 1
		end
	end

	table.insert(x1_recent_removals, t)

	return 2 <= #x1_recent_removals
end

Hooks:PostHook(GroupAIStateBase, "on_enemy_unregistered", "ESAI_GroupAIState_on_enemy_unregistered", function(self, unit)
	if not is_host() or not Config:x1_enabled() then
		return
	end

	if not Board:is_armed() then
		return
	end

	-- Safeguard 6 (part): stealth must still be live.
	if not self.whisper_mode or not self:whisper_mode() then
		return
	end

	if not unit or not alive(unit) then
		return
	end

	local brain = unit:brain()

	if not brain then
		return
	end

	-- Safeguard 3: a converted guard left for reasons that have nothing to do
	-- with hostility.
	if brain.converted and brain:converted() then
		return
	end

	-- Safeguard 2: only a guard who was carrying an unfired pager can be
	-- "missed". If the pager already ran, vanilla has already had its say.
	local unit_data = unit.unit_data and unit:unit_data()

	if not unit_data or not unit_data.has_alarm_pager then
		return
	end

	if brain._alarm_pager_has_run then
		return
	end

	local t = TimerManager:game():time()

	if x1_bulk_removal(t) then
		Log:debug("X1 suppressed: bulk removal detected")

		return
	end

	-- Safeguard 4: use the post the guard was ASSIGNED, taken from its live
	-- objective, rather than wherever the body happens to be.
	local objective = brain.objective and brain:objective()

	if not objective or not objective.pos then
		return
	end

	if not Dispatch.PROTECTED_OBJECTIVE_TYPES[objective.type] then
		-- A roaming guard has no post to miss a check-in from.
		return
	end

	local pos = objective.pos

	Dispatch:file_at_after(X1_DELAY, "missed_checkin", pos.x, pos.y, pos.z, unit:key())

	Log:info("X1: guard missed check-in; anomaly queued in %ds", X1_DELAY)
end)

Log:debug("groupaistate hooks installed (X1 %s)", Config:x1_enabled() and "ENABLED" or "off")
