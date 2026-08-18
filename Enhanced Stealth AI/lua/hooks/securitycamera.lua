-- Enhanced Stealth AI -- H6: E5 camera-to-guard handoff.
--
-- A camera that got genuinely close to alarming, and then lost the contact
-- without alarming, hands off one check to a nearby guard.
--
-- THRESHOLD IN VANILLA'S OWN UNITS (plan r2 §4.4): securitycamera.lua:783
-- quantises suspicion into six bands for its audio RTPC and network sync:
--     math.clamp(math.ceil(suspicion_level * 6), 1, 6)
-- We require band >= 5. Band 6 is the last band before the alarm; band 5 is
-- "the operator was one heartbeat from calling it in". Bands 1-4 are explicitly
-- NOT evidence and can never produce a handoff.
--
-- COUNTERPLAY PROTECTION: ECM jammers and tape loops make SecurityCamera:update
-- skip _upd_detection entirely (securitycamera.lua:59-64). A peak banked before
-- the player deploys either is DISCARDED, never carried, so the player's own
-- tools are never turned into evidence against them.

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

local STATE_IDLE = "idle"
local STATE_ARMED = "armed"

local function is_host()
	return Network and Network:is_server()
end

local function group_state()
	return managers and managers.groupai and managers.groupai:state()
end

-- Mirrors securitycamera.lua:783 exactly.
local function suspicion_band(suspicion)
	if type(suspicion) ~= "number" then
		return 0
	end

	return math.clamp(math.ceil(suspicion * Profiles.SHARED.camera_bands), 1, Profiles.SHARED.camera_bands)
end

local function record_for(camera)
	local r = rawget(camera, "_esai")

	if not r then
		r = {
			state = STATE_IDLE,
			peak_t = 0,
			x = 0,
			y = 0,
			z = 0,
			cooldown_until = 0
		}
		camera._esai = r
	end

	return r
end

local function disarm(r)
	r.state = STATE_IDLE
end

-- Position of the contact currently driving this camera's suspicion. The
-- camera verified it (securitycamera.lua:648 takes the verified branch), so
-- this is a legitimately observed position. Snapshotted and then frozen.
local function peak_position(camera)
	local best, best_progress

	for _, attention_data in pairs(camera._detected_attention_objects or {}) do
		local progress = attention_data.uncover_progress

		if type(progress) == "number" and (not best_progress or best_progress < progress) then
			local handler = attention_data.handler

			if handler and handler.get_detection_m_pos then
				local ok, pos = pcall(handler.get_detection_m_pos, handler)

				if ok and pos then
					best, best_progress = pos, progress
				end
			end
		end
	end

	return best
end

Hooks:PostHook(SecurityCamera, "_upd_suspicion", "ESAI_SecurityCamera_upd_suspicion", function(self, t)
	if not is_host() then
		return
	end

	local r = record_for(self)

	if not Config:e5_enabled() or not Board:is_armed() then
		return disarm(r)
	end

	local gs = group_state()

	if not gs or not gs.whisper_mode or not gs:whisper_mode() then
		return disarm(r)
	end

	-- Exclusion 4: camera shot out or cooled down.
	if self._destroyed then
		return disarm(r)
	end

	-- Exclusion 3: it alarmed. The alarm IS the consequence; nothing to hand
	-- off. Vanilla also tears down all contacts here (securitycamera.lua:736).
	if self._alarm_sound then
		return disarm(r)
	end

	-- Exclusion 5: player counterplay in effect -- discard any banked peak.
	if self._tape_loop_expired_clbk_id or self._tape_loop_restarting_t then
		return disarm(r)
	end

	if gs.is_ecm_jammer_active and gs:is_ecm_jammer_active("camera") then
		return disarm(r)
	end

	local suspicion = self._suspicion

	if suspicion then
		local band = suspicion_band(suspicion)

		if Profiles.SHARED.camera_arm_band <= band then
			local pos = peak_position(self)

			if pos then
				r.state = STATE_ARMED
				r.peak_t = t
				r.x, r.y, r.z = pos.x, pos.y, pos.z
			end
		end

		return
	end

	-- Suspicion is now falsy: the contact fully decayed (securitycamera.lua:713).
	if r.state ~= STATE_ARMED then
		return
	end

	disarm(r)

	-- Exclusion 7: a peak banked long ago is stale, not evidence.
	if Profiles.SHARED.camera_episode_window < t - r.peak_t then
		Log:debug("camera peak went stale; no handoff")

		return
	end

	if t < r.cooldown_until then
		Log:debug("camera handoff still cooling down")

		return
	end

	local unit = self._unit
	local observer_key = unit and alive(unit) and unit:key() or ""
	local record = Dispatch:file_at("camera_handoff", r.x, r.y, r.z, observer_key)

	if record then
		r.cooldown_until = t + Profiles.SHARED.camera_handoff_cooldown

		Log:info("camera near-miss handed off; anomaly %d filed", record.id)
	end
end)

Log:debug("securitycamera hooks installed")
