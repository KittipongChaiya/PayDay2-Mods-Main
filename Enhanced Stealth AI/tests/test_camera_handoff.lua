-- Acceptance 9a: E5 cannot trigger from insignificant camera suspicion, and
-- never punishes the player's own counterplay tools.
--
-- Exercises the REAL hook body captured from lua/hooks/securitycamera.lua.
--
-- Band arithmetic mirrors securitycamera.lua:783 -- ceil(suspicion * 6):
--   0.10 -> band 1      0.60 -> band 4      0.70 -> band 5      0.95 -> band 6
-- Arming requires band >= 5, i.e. suspicion > 4/6.

return function(T, M, ESAI)
	local Board = ESAI.Board
	local Config = ESAI.Config
	local Profiles = ESAI.Profiles

	local upd = M.captured.ESAI_SecurityCamera_upd_suspicion

	T.ok(type(upd) == "function", "camera hook body was captured")

	if type(upd) ~= "function" then
		return
	end

	-- E5 is Hardcore-only.
	Config:set("profile", "hardcore")
	Config:set("enable_e5_camera_handoff", true)

	local function fresh(suspicion)
		Board:arm()

		local cam = M.camera("cam_" .. tostring(math.random(1, 1000000)))

		cam._suspicion = suspicion
		cam._detected_attention_objects = {
			c1 = M.camera_contact(suspicion or 0, 10, 20, 30)
		}

		return cam
	end

	-- Drives a full episode: rise to `peak`, then decay to nothing.
	local function episode(cam, peak_t, decay_t)
		upd(cam, peak_t)

		cam._suspicion = false
		cam._detected_attention_objects = {}

		upd(cam, decay_t)
	end

	-- --- bands 1-4 are never evidence ---------------------------------------

	for _, faint in ipairs({ 0.05, 0.2, 0.4, 0.6, 0.66 }) do
		local cam = fresh(faint)

		episode(cam, 1, 2)

		T.eq(Board:count(), 0, string.format("suspicion %.2f (band <= 4) files nothing", faint))
	end

	-- --- band 5 with a clean decay DOES hand off -----------------------------

	local cam = fresh(0.7)

	episode(cam, 1, 2)

	T.eq(Board:count(), 1, "band 5 followed by full decay files exactly one anomaly")

	local rec = Board:records()[1]

	T.eq(rec.source, "camera_handoff", "anomaly is attributed to the camera")
	T.eq(rec.pos_x, 10, "anomaly sits at the observed position, frozen")

	-- --- one-shot: the same episode cannot fire twice ------------------------

	upd(cam, 3)

	T.eq(Board:count(), 1, "a decayed camera does not keep filing")

	-- --- cooldown blocks a rapid second episode ------------------------------

	cam._suspicion = 0.8
	cam._detected_attention_objects = {
		c1 = M.camera_contact(0.8, 10, 20, 30)
	}

	upd(cam, 4)

	cam._suspicion = false
	cam._detected_attention_objects = {}

	upd(cam, 5)

	T.eq(Board:count(), 1, "second episode inside the cooldown files nothing")

	-- After the cooldown, and in a different segment so dedupe does not mask it.
	M.nav_seg_for_pos = function()
		return 2
	end

	local after = Profiles.SHARED.camera_handoff_cooldown + 10

	cam._suspicion = 0.8
	cam._detected_attention_objects = {
		c1 = M.camera_contact(0.8, 10, 20, 30)
	}

	upd(cam, after)

	cam._suspicion = false
	cam._detected_attention_objects = {}

	upd(cam, after + 1)

	T.eq(Board:count(), 2, "a fresh episode after the cooldown may hand off again")

	M.nav_seg_for_pos = function()
		return 1
	end

	-- --- an alarming camera never hands off ---------------------------------

	local alarmed = fresh(0.9)

	upd(alarmed, 1)

	alarmed._alarm_sound = true
	alarmed._suspicion = false
	alarmed._detected_attention_objects = {}

	upd(alarmed, 2)

	T.eq(Board:count(), 0, "a camera that alarmed hands off nothing; the alarm IS the consequence")

	-- --- counterplay: tape loop discards a banked peak ----------------------

	local looped = fresh(0.9)

	upd(looped, 1)

	looped._tape_loop_restarting_t = 5

	upd(looped, 2)

	looped._tape_loop_restarting_t = nil
	looped._suspicion = false
	looped._detected_attention_objects = {}

	upd(looped, 3)

	T.eq(Board:count(), 0, "a tape loop discards the banked peak instead of banking it against the player")

	-- --- counterplay: ECM jammer discards a banked peak ---------------------

	local jammed = fresh(0.9)

	upd(jammed, 1)

	M.group_state._ecm = true

	upd(jammed, 2)

	M.group_state._ecm = false
	jammed._suspicion = false
	jammed._detected_attention_objects = {}

	upd(jammed, 3)

	T.eq(Board:count(), 0, "an ECM jammer discards the banked peak")

	-- --- a destroyed camera hands off nothing --------------------------------

	local broken = fresh(0.9)

	upd(broken, 1)

	broken._destroyed = true
	broken._suspicion = false
	broken._detected_attention_objects = {}

	upd(broken, 2)

	T.eq(Board:count(), 0, "a destroyed camera hands off nothing")

	-- --- a stale peak is not evidence ---------------------------------------

	local stale = fresh(0.9)

	upd(stale, 1)

	stale._suspicion = false
	stale._detected_attention_objects = {}

	upd(stale, 1 + Profiles.SHARED.camera_episode_window + 5)

	T.eq(Board:count(), 0, "a peak that decayed long after the episode window is discarded")

	-- --- profile gating ------------------------------------------------------

	Config:set("profile", "tactical")

	local gated = fresh(0.9)

	episode(gated, 1, 2)

	T.eq(Board:count(), 0, "camera handoff never fires below Hardcore")

	Config:set("profile", "hardcore")
	Config:set("enable_e5_camera_handoff", false)

	local toggled = fresh(0.9)

	episode(toggled, 1, 2)

	T.eq(Board:count(), 0, "the user toggle disables camera handoff on Hardcore")

	Config:set("enable_e5_camera_handoff", true)

	-- --- whisper mode ends: no handoff ---------------------------------------

	local ended = fresh(0.9)

	upd(ended, 1)

	M.group_state._whisper = false
	ended._suspicion = false
	ended._detected_attention_objects = {}

	upd(ended, 2)

	T.eq(Board:count(), 0, "no handoff once stealth is over")

	M.group_state._whisper = true

	-- --- clients do nothing --------------------------------------------------

	M.is_server = false

	local client_cam = fresh(0.9)

	episode(client_cam, 1, 2)

	T.eq(Board:count(), 0, "a client files nothing; the host owns every decision")

	M.is_server = true

	Board:disarm()
end
