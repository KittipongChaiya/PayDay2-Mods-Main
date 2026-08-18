-- Enhanced Stealth AI -- H1 (perception tuning) and H3 (E3 lost-contact core).
--
-- ALIAS NOTE (plan r2 §4.3): CopLogicIdle functions are copied by reference into
-- other logic tables at load time (coplogicarrest.lua:2-4, coplogicattack.lua:15,
-- coplogicsniper.lua:9, coplogictravel.lua:9, coplogicphalanx*.lua:4). Those
-- files load after this one, so they alias the HOOKED function. Additionally
-- CopLogicGuard queues CopLogicIdle._upd_enemy_detection directly
-- (coplogicguard.lua:49). Every hook body below is therefore state-checked
-- (host + whisper mode + data.cool) rather than assuming an idle context.

dofile(ModPath .. "lua/boot.lua")

local ESAI = _G.EnhancedStealthAI

if not ESAI or not ESAI.enabled then
	return
end

local Board = ESAI.Board
local Fairness = ESAI.Fairness
local Config = ESAI.Config
local Dispatch = ESAI.Dispatch
local Log = ESAI.Log

-- ---------------------------------------------------------------------------
-- Shared guards
-- ---------------------------------------------------------------------------

local function is_host()
	return Network and Network:is_server()
end

local function stealth_active()
	local gs = managers and managers.groupai and managers.groupai:state()

	return gs and gs.whisper_mode and gs:whisper_mode() and true or false
end

-- ---------------------------------------------------------------------------
-- H1: per-profile stealth perception tuning (D1)
-- ---------------------------------------------------------------------------

-- CRITICAL: charactertweakdata.lua:9730 and :9766 alias
-- presets.detection.guard.ntl and presets.detection.sniper.ntl to the SAME
-- table object as presets.detection.normal.ntl. Mutating my_data.detection in
-- place would rewrite detection for every character type in the game,
-- permanently. We always replace the reference with a fresh copy.
Hooks:PostHook(CopLogicIdle, "enter", "ESAI_CopLogicIdle_enter", function(data)
	if not is_host() or not stealth_active() then
		return
	end

	local my_data = data and data.internal_data

	if not my_data or type(my_data.detection) ~= "table" then
		return
	end

	-- Only cool (stealth) guards. An alarmed guard keeps vanilla perception.
	if not data.cool then
		return
	end

	-- Vanilla lets an objective override the detection profile
	-- (coplogicidle.lua:34-35). Respect that; a mission script outranks us.
	if data.objective and data.objective.detection then
		return
	end

	-- Idempotence: never re-tune a table we already produced.
	if my_data.detection._esai_tuned then
		return
	end

	local profile = Config:profile()
	local tuned = Fairness.clamp_detection(profile)
	local copy = {}

	for k, v in pairs(my_data.detection) do
		copy[k] = v
	end

	copy.dis_max = tuned.dis_max
	copy.angle_max = tuned.angle_max
	copy.delay = {
		tuned.delay_min,
		tuned.delay_max
	}
	copy._esai_tuned = true

	my_data.detection = copy
end)

-- ---------------------------------------------------------------------------
-- H3: E3 lost-contact follow-up -- the mod's core mechanism
-- ---------------------------------------------------------------------------

-- A guard whose notice_progress on something concerning peaked above the
-- profile threshold and then decayed away files an anomaly at the position
-- where that evidence was last legitimately seen.
--
-- Anti-tracking (plan r2 §3.1): the position is snapshotted at the tick of peak
-- notice -- a tick on which vanilla proved line of sight, because
-- notice_progress only rises when the visibility raycast passed
-- (coplogicbase.lua:597-604, 609-648). It is then frozen and never refreshed.

local function peak_store(data)
	local store = rawget(data, "_esai_peaks")

	if not store then
		store = {}
		data._esai_peaks = store
	end

	return store
end

local function concerning(info)
	-- Same bar vanilla uses to decide something is worth reporting as
	-- suspicion at all (coplogicbase.lua:672). Excludes fellow guards.
	local settings = info and info.settings

	if not settings or type(settings.reaction) ~= "number" then
		return false
	end

	return AIAttentionObject.REACT_SCARED <= settings.reaction
end

local function detection_pos(info)
	local handler = info and info.handler

	if not handler or not handler.get_detection_m_pos then
		return nil
	end

	local ok, pos = pcall(handler.get_detection_m_pos, handler)

    if not ok or not pos then
		return nil
	end

	return pos
end

local function file_lost_contact(data, peak)
	local record = Dispatch:file_at("lost_contact", peak.x, peak.y, peak.z, data.key)

	if record then
		Log:debug("guard lost a contact at peak %.2f; anomaly %d filed", peak.peak, record.id)
	end
end

Hooks:PostHook(CopLogicIdle, "_upd_enemy_detection", "ESAI_CopLogicIdle_upd_enemy_detection", function(data)
	if not is_host() or not stealth_active() then
		return
	end

	if not data or not data.cool or not Config:e3_enabled() then
		return
	end

	if not Board:is_armed() then
		return
	end

	local detected = data.detected_attention_objects

	if type(detected) ~= "table" then
		return
	end

	local store = peak_store(data)
	local threshold = Config:profile().lost_contact_threshold

	-- Track rising peaks while contact is live.
	for u_key, info in pairs(detected) do
		if info.identified then
			-- Vanilla escalation owns this contact now; we must not interfere.
			store[u_key] = nil
		elseif type(info.notice_progress) == "number" and concerning(info) then
			local prev = store[u_key]

			if not prev or prev.peak < info.notice_progress then
				local pos = detection_pos(info)

				if pos then
					store[u_key] = {
						peak = info.notice_progress,
						x = pos.x,
						y = pos.y,
						z = pos.z
					}
				end
			end
		end
	end

	-- Contact released: vanilla destroyed the attention object (notice_progress
	-- fell below zero, coplogicbase.lua:664-667) or it aged out.
	for u_key, peak in pairs(store) do
		if not detected[u_key] then
			if threshold <= peak.peak then
				file_lost_contact(data, peak)
			end

			store[u_key] = nil
		end
	end
end)

Log:debug("coplogicidle hooks installed")
