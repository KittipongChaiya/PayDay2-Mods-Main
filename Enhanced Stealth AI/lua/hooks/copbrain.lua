-- Enhanced Stealth AI -- H4 (D2 pager patience) and H5 (E4 pager bluff residue).

dofile(ModPath .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI or not ESAI.enabled then
	return
end

local Board = ESAI.Board
local Config = ESAI.Config
local Dispatch = ESAI.Dispatch
local Fairness = ESAI.Fairness
local Log = ESAI.Log

local function is_host()
	return Network and Network:is_server()
end

local function group_state()
	return managers and managers.groupai and managers.groupai:state()
end

local function stealth_active()
	local gs = group_state()

	return gs and gs.whisper_mode and gs:whisper_mode() and true or false
end

-- ---------------------------------------------------------------------------
-- H4: pager patience (D2 -- DIRECT/EXTENSION borderline, plan r2 §2.1)
-- ---------------------------------------------------------------------------

-- Vanilla rolls total_nr_calls from tweak_data.player.alarm_pager.nr_of_calls,
-- which is {2,2} (playertweakdata.lua:185-188), at copbrain.lua:1348. We adjust
-- the rolled value on this unit only. We deliberately do NOT write the shared
-- tweak table, which would change every pager in every heist for the process
-- lifetime.
--
-- Raising the count to 3 reuses call_duration[2] via the index clamp at
-- copbrain.lua:1521 -- a path vanilla's own data never reaches. That is why
-- this is classified as extending behaviour, not merely reconfiguring it.
Hooks:PostHook(CopBrain, "begin_alarm_pager", "ESAI_CopBrain_begin_alarm_pager", function(self)
	if not is_host() or not stealth_active() then
		return
	end

	local pager_data = self._alarm_pager_data

	-- Vanilla early-returns when the pager already ran (copbrain.lua:1342-1344).
	if not pager_data or pager_data.nr_calls_made ~= 0 then
		return
	end

	local wanted = Config:profile().pager_calls
	local ceiling = Fairness.CLAMPS.pager_calls_ceiling

	if type(wanted) ~= "number" then
		return
	end

	if ceiling < wanted then
		wanted = ceiling
	end

	-- Never make the player's job easier than vanilla by shortening the pager.
	if wanted <= pager_data.total_nr_calls then
		return
	end

	pager_data.total_nr_calls = wanted

	Log:debug("pager patience raised to %d calls", wanted)
end)

-- ---------------------------------------------------------------------------
-- H5: pager bluff residue (E4)
-- ---------------------------------------------------------------------------

-- A dispatcher who accepted a bluff is not fully satisfied. File an anomaly at
-- the pager unit's own position so somebody wanders past later.
--
-- Success detection without a PreHook: on a FAILED bluff vanilla calls
-- on_police_called("alarm_pager_bluff_failed") (copbrain.lua:1428), which ends
-- stealth. So if we are here on "complete" and stealth is still live and the
-- police have not been called, the bluff was accepted.
Hooks:PostHook(CopBrain, "on_alarm_pager_interaction", "ESAI_CopBrain_pager_interaction", function(self, status)
	if not is_host() or status ~= "complete" then
		return
	end

	if not Config:e4_enabled() or not Board:is_armed() then
		return
	end

	local gs = group_state()

	if not gs or not stealth_active() then
		return
	end

	if gs.is_police_called and gs:is_police_called() then
		-- Bluff failed. The alarm is the consequence; nothing to add.
		return
	end

	local unit = self._unit

	if not unit or not alive(unit) then
		return
	end

	local movement = unit:movement()

	if not movement or not movement.m_pos then
		return
	end

	local ok, pos = pcall(movement.m_pos, movement)

	if not ok or not pos then
		return
	end

	local record = Dispatch:file_at("pager_bluff", pos.x, pos.y, pos.z, unit:key())

	if record then
		Log:info("pager bluff accepted but not forgotten; anomaly %d filed", record.id)
	end
end)

Log:debug("copbrain hooks installed")
