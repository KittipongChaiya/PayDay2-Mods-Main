-- H1 (perception tuning) and H3 (E3 lost-contact), exercised through the REAL
-- hook bodies captured from lua/hooks/coplogicidle.lua.
--
-- Covers acceptance 9f behaviourally: the anomaly must land where the evidence
-- WAS, not where the observed party went.

return function(T, M, ESAI)
	local Board = ESAI.Board
	local Config = ESAI.Config
	local Fairness = ESAI.Fairness
	local Profiles = ESAI.Profiles

	local enter = M.captured.ESAI_CopLogicIdle_enter
	local upd = M.captured.ESAI_CopLogicIdle_upd_enemy_detection

	T.ok(type(enter) == "function", "H1 body captured")
	T.ok(type(upd) == "function", "H3 body captured")

	if type(enter) ~= "function" or type(upd) ~= "function" then
		return
	end

	Config:set("profile", "hardcore")

	-- Never index the board directly: if a regression stops an anomaly being
	-- filed, we want a clean FAIL, not a nil-index crash that aborts the run and
	-- hides every later suite.
	local function first_record(label)
		local r = Board:records()[1]

		T.ok(r ~= nil, label .. ": expected a record on the board")

		return r or {}
	end

	-- =======================================================================
	-- H1: perception tuning must never write the shared vanilla preset
	-- =======================================================================

	-- Stands in for presets.detection.normal.ntl, which charactertweakdata.lua
	-- :9730 and :9766 alias into the guard and sniper presets. If we ever mutate
	-- it in place, every character type in the game changes at once.
	local SHARED_NTL = {
		dis_max = 4000,
		angle_max = 60,
		delay = {
			0.2,
			2.0
		}
	}

	local function guard_data(opts)
		opts = opts or {}

		return {
			key = opts.key or "guard_1",
			cool = opts.cool ~= false,
			t = opts.t or 0,
			objective = opts.objective,
			internal_data = {
				detection = opts.detection or SHARED_NTL
			},
			detected_attention_objects = {}
		}
	end

	local d = guard_data()

	enter(d)

	T.eq(SHARED_NTL.dis_max, 4000, "shared vanilla preset dis_max untouched")
	T.eq(SHARED_NTL.angle_max, 60, "shared vanilla preset angle_max untouched")
	T.eq(SHARED_NTL.delay[1], 0.2, "shared vanilla preset delay untouched")
	T.ok(d.internal_data.detection ~= SHARED_NTL, "guard got its own detection table")

	local hc = Profiles.DEFS.hardcore

	T.eq(d.internal_data.detection.dis_max, hc.dis_max, "tuned dis_max applied")
	T.eq(d.internal_data.detection.angle_max, hc.angle_max, "tuned angle_max applied")
	T.eq(d.internal_data.detection.delay[1], hc.delay_min, "tuned reaction floor applied")
	T.ok(d.internal_data.detection.delay ~= SHARED_NTL.delay, "delay table is a fresh table, not shared")

	-- Idempotence: re-entering must not re-wrap.
	local first = d.internal_data.detection

	enter(d)

	T.ok(d.internal_data.detection == first, "re-entering idle does not re-tune")

	-- An alarmed guard keeps vanilla perception.
	local hot = guard_data({ cool = false })

	enter(hot)

	T.ok(hot.internal_data.detection == SHARED_NTL, "alarmed guards are left on vanilla perception")

	-- A mission-script detection override outranks us.
	local scripted = guard_data({ objective = { detection = { dis_max = 123 } } })

	enter(scripted)

	T.ok(scripted.internal_data.detection == SHARED_NTL, "an objective-supplied detection profile is respected")

	-- Clients do nothing.
	M.is_server = false

	local client = guard_data()

	enter(client)

	T.ok(client.internal_data.detection == SHARED_NTL, "clients never tune perception")

	M.is_server = true

	-- =======================================================================
	-- H3: lost-contact follow-up
	-- =======================================================================

	local function contact(progress, x, y, z, opts)
		opts = opts or {}

		local pos = {
			x = x,
			y = y,
			z = z
		}

		return {
			notice_progress = progress,
			identified = opts.identified or false,
			settings = {
				reaction = opts.reaction or AIAttentionObject.REACT_SCARED
			},
			handler = {
				get_detection_m_pos = function()
					return Vector3(pos.x, pos.y, pos.z)
				end
			},
			_move = function(nx, ny, nz)
				pos.x, pos.y, pos.z = nx, ny, nz
			end
		}
	end

	-- --- a peak above threshold, then a release, files one anomaly ----------

	Board:arm()

	local data = guard_data({ key = "guard_A" })
	local c = contact(0.9, 500, 600, 700)

	data.detected_attention_objects.target = c

	upd(data)

	T.eq(Board:count(), 0, "nothing is filed while contact is live")

	data.detected_attention_objects.target = nil

	upd(data)

	T.eq(Board:count(), 1, "losing a strong contact files exactly one anomaly")

	local rec = first_record("lost contact")

	T.eq(rec.source, "lost_contact", "attributed to lost contact")
	T.eq(rec.observer_key, "guard_A", "observer recorded")
	T.eq(rec.pos_x, 500, "anomaly sits at the observed position")
	T.ok(Fairness.assert_record_clean(rec), "record satisfies the anti-tracking guarantee")

	-- --- 9f: the anomaly must NOT follow the target -------------------------

	Board:arm()

	local chase = guard_data({ key = "guard_B" })
	local runner = contact(0.9, 100, 100, 100)

	chase.detected_attention_objects.target = runner

	upd(chase)

	-- The observed party legs it. A tracking implementation would follow.
	runner._move(9999, 9999, 9999)
	chase.detected_attention_objects.target = nil

	upd(chase)

	T.eq(Board:count(), 1, "one anomaly filed after the target fled")

	local frozen = first_record("frozen position")

	T.eq(frozen.pos_x, 100, "anomaly stays at the LAST OBSERVED position, not the current one")
	T.eq(frozen.pos_y, 100, "…y frozen")
	T.eq(frozen.pos_z, 100, "…z frozen")

	-- --- a faint glance is not evidence -------------------------------------

	Board:arm()

	local faint_data = guard_data({ key = "guard_C" })
	local threshold = Config:profile().lost_contact_threshold

	faint_data.detected_attention_objects.target = contact(threshold - 0.1, 1, 2, 3)

	upd(faint_data)

	faint_data.detected_attention_objects.target = nil

	upd(faint_data)

	T.eq(Board:count(), 0, "a glance below the evidence threshold files nothing")

	-- --- vanilla owns identified contacts -----------------------------------

	Board:arm()

	local ident = guard_data({ key = "guard_D" })

	ident.detected_attention_objects.target = contact(0.9, 1, 2, 3)

	upd(ident)

	ident.detected_attention_objects.target.identified = true

	upd(ident)

	ident.detected_attention_objects.target = nil

	upd(ident)

	T.eq(Board:count(), 0, "a contact vanilla identified is left entirely to vanilla escalation")

	-- --- fellow guards are not anomalies ------------------------------------

	Board:arm()

	local friendly = guard_data({ key = "guard_E" })

	friendly.detected_attention_objects.mate = contact(0.9, 1, 2, 3, {
		reaction = AIAttentionObject.REACT_IDLE
	})

	upd(friendly)

	friendly.detected_attention_objects.mate = nil

	upd(friendly)

	T.eq(Board:count(), 0, "an unconcerning contact never becomes evidence")

	-- --- peak tracking keeps the HIGHEST point, not the latest --------------

	Board:arm()

	local peaky = guard_data({ key = "guard_F" })
	local pc = contact(0.9, 42, 43, 44)

	peaky.detected_attention_objects.target = pc

	upd(peaky)

	-- Decays but has not been released yet; position also moves.
	pc.notice_progress = 0.2

	pc._move(777, 777, 777)

	upd(peaky)

	peaky.detected_attention_objects.target = nil

	upd(peaky)

	T.eq(Board:count(), 1, "the peak is what counts, not the value at release")
	T.eq(first_record("peak position").pos_x, 42, "and the position recorded is the one at peak")

	-- --- an alarmed guard files nothing -------------------------------------

	Board:arm()

	local hot_obs = guard_data({ key = "guard_G", cool = false })

	hot_obs.detected_attention_objects.target = contact(0.9, 1, 2, 3)

	upd(hot_obs)

	hot_obs.detected_attention_objects.target = nil

	upd(hot_obs)

	T.eq(Board:count(), 0, "an alarmed guard does not file anomalies")

	-- --- profile gating: E3 is the core and is on everywhere ----------------

	for _, pid in ipairs(Profiles.ORDER) do
		Config:set("profile", pid)

		T.ok(Config:e3_enabled(), "lost-contact follow-up is active on " .. pid)
	end

	-- --- clients file nothing ------------------------------------------------

	Config:set("profile", "hardcore")
	Board:arm()

	M.is_server = false

	local client_obs = guard_data({ key = "guard_H" })

	client_obs.detected_attention_objects.target = contact(0.9, 1, 2, 3)

	upd(client_obs)

	client_obs.detected_attention_objects.target = nil

	upd(client_obs)

	T.eq(Board:count(), 0, "a client files nothing; the host owns every decision")

	M.is_server = true

	Board:disarm()
end
