-- Board behaviour: dedupe, expiry, budget, lifecycle, and the anti-tracking
-- guarantee applied to every record the board actually produces.

return function(T, M, ESAI)
	local Board = ESAI.Board
	local Config = ESAI.Config
	local Fairness = ESAI.Fairness
	local Profiles = ESAI.Profiles

	Config:set("profile", "tactical")

	-- --- disarmed board refuses everything ----------------------------------

	Board:disarm()

	local r, why = Board:file("lost_contact", 1, 2, 3, 10, "g1", 0)

	T.ok(r == nil, "a disarmed board files nothing")
	T.eq(why, "board not armed", "and says why")

	-- --- arming -------------------------------------------------------------

	Board:arm()

	T.ok(Board:is_armed(), "board arms")
	T.eq(Board:count(), 0, "arming starts from empty")

	-- --- illegal sources are refused ----------------------------------------

	local bad = Board:file("criminal_record", 1, 2, 3, 10, "g1", 0)

	T.ok(bad == nil, "illegal source refused")

	local nonnum = Board:file("lost_contact", "x", 2, 3, 10, "g1", 0)

	T.ok(nonnum == nil, "non-numeric position refused")

	local noseg = Board:file("lost_contact", 1, 2, 3, nil, "g1", 0)

	T.ok(noseg == nil, "missing nav_seg refused")

	-- --- filing and the record guarantee ------------------------------------

	local rec = Board:file("lost_contact", 100, 200, 300, 11, "guard_a", 0)

	T.ok(rec ~= nil, "a legal anomaly is filed")
	T.eq(Board:count(), 1, "board holds it")
	T.ok(Fairness.assert_record_clean(rec), "the produced record satisfies the anti-tracking guarantee")
	T.eq(rec.pos_x, 100, "position is stored as plain scalars")
	T.eq(rec.state, Board.STATE_PENDING, "new records start pending")

	-- --- dedupe by nav_seg ---------------------------------------------------

	local dupe, dwhy = Board:file("camera_handoff", 111, 222, 333, 11, "cam_a", 2)

    T.ok(dupe == nil, "a second anomaly in the same nav segment does not create a record")
	T.eq(dwhy, "deduped", "and reports the dedupe")
	T.eq(Board:count(), 1, "still one record")
	T.eq(rec.credibility, 2, "credibility rises instead")
	T.eq(rec.filed_t, 2, "and the timestamp refreshes")
	T.eq(rec.pos_x, 100, "the frozen position is NOT moved by the refresh")

	-- --- capacity ------------------------------------------------------------

	for i = 1, Profiles.SHARED.board_capacity + 3 do
		Board:file("lost_contact", i, i, i, 100 + i, "g" .. i, 3)
	end

	T.ok(Board:count() <= Profiles.SHARED.board_capacity, "board never exceeds its capacity")

	-- --- expiry --------------------------------------------------------------

	Board:arm()

	local old = Board:file("lost_contact", 1, 1, 1, 20, "g1", 0)
	local lifetime = Config:profile().anomaly_lifetime

	Board:sweep(lifetime - 1)

	T.eq(Board:count(), 1, "a record inside its lifetime survives a sweep")

	Board:sweep(lifetime + 1)

	T.eq(Board:count(), 0, "a stale record is swept regardless of where anyone is")

	-- --- dispatch budget -----------------------------------------------------

	Board:arm()
	Config:set("profile", "vanilla_plus")

	local a = Board:file("lost_contact", 1, 1, 1, 30, "g1", 0)
	local b = Board:file("lost_contact", 2, 2, 2, 31, "g2", 0)

	T.ok(a and b, "two anomalies in different segments both file")
	T.ok(Board:can_dispatch(), "budget available at rest")

	Board:mark_dispatched(a, "ESAI_1", 10)

	T.eq(Board:active_count(), 1, "dispatch is counted")
	T.ok(not Board:can_dispatch(), "vanilla_plus allows only one concurrent investigation")

	Config:set("profile", "hardcore")

	T.ok(Board:can_dispatch(), "hardcore allows more concurrent investigations")

	-- --- dispatch delay gating ----------------------------------------------

	Config:set("profile", "vanilla_plus")
	Board:arm()

	local c = Board:file("lost_contact", 1, 1, 1, 40, "g1", 0)
	local delay = Config:profile().dispatch_delay

	T.ok(Board:next_dispatchable(delay - 0.1) == nil, "nothing dispatches before the escalation delay")
	T.ok(Board:next_dispatchable(delay + 0.1) == c, "the anomaly becomes dispatchable after it")

	-- --- credibility ordering ------------------------------------------------

	Board:arm()

	local low = Board:file("lost_contact", 1, 1, 1, 50, "g1", 0)
	local high = Board:file("lost_contact", 2, 2, 2, 51, "g2", 0)

	Board:file("lost_contact", 2, 2, 2, 51, "g3", 0)

	T.eq(high.credibility, 2, "corroborated anomaly gains credibility")
	T.eq(Board:next_dispatchable(100), high, "the better-corroborated anomaly is dispatched first")

	-- --- reinvestigation caps ------------------------------------------------

	Config:set("profile", "vanilla_plus")
	Board:arm()

	local once = Board:file("lost_contact", 1, 1, 1, 60, "g1", 0)

	Board:mark_dispatched(once, "ESAI_x", 1)
	Board:file("lost_contact", 1, 1, 1, 60, "g1", 2)

	T.eq(once.state, Board.STATE_DISPATCHED, "vanilla_plus never re-investigates")

	Config:set("profile", "hardcore")
	Board:arm()

	local twice = Board:file("lost_contact", 1, 1, 1, 61, "g1", 0)

	Board:mark_dispatched(twice, "ESAI_y", 1)
	Board:file("lost_contact", 1, 1, 1, 61, "g1", 2)

	T.eq(twice.state, Board.STATE_PENDING, "hardcore re-queues a refreshed anomaly")

	-- --- disarm wipes everything --------------------------------------------

	Board:disarm()

	T.eq(Board:count(), 0, "disarming clears the board")
	T.ok(not Board:is_armed(), "and leaves it disarmed")
end
