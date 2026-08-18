-- Acceptance 9f (E3 cannot track) and the legal-source whitelist.

return function(T, M, ESAI)
	local Fairness = ESAI.Fairness

	-- --- legal source whitelist ---------------------------------------------

	T.ok(Fairness.admit("lost_contact"), "lost_contact is a legal source")
	T.ok(Fairness.admit("pager_bluff"), "pager_bluff is a legal source")
	T.ok(Fairness.admit("camera_handoff"), "camera_handoff is a legal source")
	T.ok(Fairness.admit("missed_checkin"), "missed_checkin is a legal source")

	T.ok(not Fairness.admit("criminal_record"), "criminal_record is not a legal source")
	T.ok(not Fairness.admit("area_criminal_units"), "area.criminal.units is not a legal source")
	T.ok(not Fairness.admit("player_position"), "raw player position is not a legal source")
	T.ok(not Fairness.admit(nil), "nil source is rejected")
	T.ok(not Fairness.admit(""), "empty source is rejected")

	-- --- 9f: structural anti-tracking ---------------------------------------

	local good = {
		id = 1,
		source = "lost_contact",
		pos_x = 1.5,
		pos_y = 2.5,
		pos_z = 3.5,
		nav_seg = 7,
		observer_key = "guard_1",
		filed_t = 10,
		credibility = 1,
		state = "pending",
		dispatch_count = 0,
		dispatch_t = 0,
		dwell_until = 0,
		assigned_key = "",
		so_id = ""
	}

	T.ok(Fairness.assert_record_clean(good), "a well-formed record passes")

	-- Anything that could carry a live handle must be refused.
	local function rejects(mutate, label)
		local r = {}

		for k, v in pairs(good) do
			r[k] = v
		end

		mutate(r)

		local ok = Fairness.assert_record_clean(r)

		T.ok(not ok, label)
	end

	rejects(function(r)
		r.unit = M.unit("player")
	end, "record carrying a `unit` key is refused")

	rejects(function(r)
		r.u_key = "player_1"
	end, "record carrying a `u_key` is refused")

	rejects(function(r)
		r.criminal_record = "anything"
	end, "record carrying a `criminal_record` is refused")

	rejects(function(r)
		r.tracker = "anything"
	end, "record carrying a `tracker` is refused")

	rejects(function(r)
		r.pos = {
			x = 1
		}
	end, "record carrying a nested table is refused (must be flat scalars)")

	rejects(function(r)
		r.refresh = function()
			return 1
		end
	end, "record carrying a function is refused")

	-- A Vector3 in the mock is a table, so cover the userdata branch directly.
	local ud_record = {
		id = 1,
		handle = M.userdata_stub
	}

	if M.userdata_stub ~= nil then
		T.ok(not Fairness.assert_record_clean(ud_record), "record carrying userdata is refused")
	else
		-- No userdata available under the harness; assert the rule exists.
		T.ok(type(Fairness.FORBIDDEN_RECORD_KEYS) == "table", "forbidden-key table is present")
	end

	T.ok(not Fairness.assert_record_clean("not a table"), "non-table record is refused")

	-- --- profile validation catches real violations -------------------------

	local bad = {
		id = "bad",
		delay_min = 0.01,
		delay_max = 0.5,
		angle_max = 120,
		dis_max = 10000,
		max_concurrent = 99,
		anomaly_lifetime = 9999,
		dispatch_delay = 0,
		lost_contact_threshold = 0.01,
		dispatch_radius = 999999,
		pager_calls = 99
	}

	local ok, errs = Fairness.validate_profile(bad)

	T.ok(not ok, "a superhuman profile is rejected")
	T.ok(#errs >= 8, string.format("every violated clamp is reported (got %d)", #errs))
end
