-- Acceptance 9b (Hardcore is not a perception mode), 9d (X1 off by default),
-- 9e (config carries no gameplay state), plus the shared-table hazard guard.

return function(T, M, ESAI)
	local Profiles = ESAI.Profiles
	local Fairness = ESAI.Fairness
	local Config = ESAI.Config

	-- --- every profile passes the fairness contract --------------------------

	local ok, errs = Fairness.validate_all()

	T.ok(ok, "all profiles pass fairness.validate_all: " .. table.concat(errs or {}, "; "))

	-- --- 9b: response quality dominates perception ---------------------------

	local min_response, max_perception, response, perception = Fairness.profile_scales()

	T.ok(min_response > 2.0, string.format("weakest response lever scales %.2fx (need > 2.0)", min_response))
	T.ok(max_perception < 1.15, string.format("strongest perception lever scales %.2fx (need < 1.15)", max_perception))
	T.ok(max_perception < min_response, "perception must scale slower than every response lever")

	-- Named levers, so a regression points at the culprit.
	T.ok(2.0 < response.anomaly_lifetime, "anomaly_lifetime scales > 2x")
	T.ok(2.0 < response.max_concurrent, "max_concurrent scales > 2x")
	T.ok(2.0 < response.dispatch_delay, "dispatch speed scales > 2x")
	T.ok(perception.dis_max <= 1.10, "dis_max grows by at most 10%")
	T.ok(perception.angle_max <= 1.10, "angle_max grows by at most 10%")

	-- --- Hardcore stays well under vanilla's OWN alarmed profile -------------

	local hc = Profiles.DEFS.hardcore
	local alarmed = Profiles.VANILLA_IDLE

	T.ok(hc.angle_max <= 0.55 * alarmed.angle_max, "hardcore angle_max <= 55% of vanilla alarmed")
	T.ok(hc.dis_max <= 0.45 * alarmed.dis_max, "hardcore dis_max <= 45% of vanilla alarmed")
	T.ok(hc.delay_min >= Fairness.CLAMPS.delay_min_floor, "hardcore reaction floor respects the human bound")

	-- --- clamp_detection never mutates its source ---------------------------

	local vanilla_copy = {
		dis_max = Profiles.VANILLA_NTL.dis_max,
		angle_max = Profiles.VANILLA_NTL.angle_max,
		delay_min = Profiles.VANILLA_NTL.delay_min,
		delay_max = Profiles.VANILLA_NTL.delay_max
	}

	local tuned = Fairness.clamp_detection(Profiles.DEFS.hardcore)

	T.eq(Profiles.VANILLA_NTL.dis_max, vanilla_copy.dis_max, "VANILLA_NTL.dis_max untouched")
	T.eq(Profiles.VANILLA_NTL.angle_max, vanilla_copy.angle_max, "VANILLA_NTL.angle_max untouched")
	T.ok(tuned ~= Profiles.VANILLA_NTL, "clamp_detection returns a new table")

	-- --- clamps actually bite -----------------------------------------------

	local absurd = Fairness.clamp_detection({
		dis_max = 999999,
		angle_max = 180,
		delay_min = 0,
		delay_max = 0
	})

	T.eq(absurd.dis_max, Fairness.CLAMPS.dis_max_ceiling, "absurd dis_max is clamped")
	T.eq(absurd.angle_max, Fairness.CLAMPS.angle_max_ceiling, "absurd angle_max is clamped")
	T.eq(absurd.delay_min, Fairness.CLAMPS.delay_min_floor, "zero reaction time is clamped to the human floor")
	T.ok(absurd.delay_max >= absurd.delay_min, "delay_max never falls below delay_min")

	-- --- 9d: X1 ships OFF ----------------------------------------------------

	T.eq(Config.DEFAULTS.enable_x1_missed_checkin, false, "X1 default is OFF")
	T.eq(Config:x1_enabled(), false, "X1 reads as disabled on a fresh config")

	-- --- 9e: config schema carries no gameplay state -------------------------

	local clean, cerrs = Config:assert_no_gameplay_state()

	T.ok(clean, "fresh config passes assert_no_gameplay_state: " .. table.concat(cerrs or {}, "; "))

	local schema_n = 0

	for _ in pairs(Config.SCHEMA) do
		schema_n = schema_n + 1
	end

	T.eq(schema_n, 4, "config schema is exactly the four declared setting keys")

	Config._data.anomaly_history = {}

	local dirty = Config:assert_no_gameplay_state()

	T.ok(not dirty, "smuggled gameplay state is rejected")
	T.eq(Config:save(), false, "save() refuses to write a config carrying gameplay state")

	Config._data.anomaly_history = nil

	-- --- E5 toggle can narrow but never widen the profile --------------------

	Config:set("profile", "vanilla_plus")
	Config:set("enable_e5_camera_handoff", true)

	T.eq(Config:e5_enabled(), false, "camera handoff stays off below Hardcore even when toggled on")

	Config:set("profile", "hardcore")

	T.eq(Config:e5_enabled(), true, "camera handoff available on Hardcore")

	Config:set("enable_e5_camera_handoff", false)

	T.eq(Config:e5_enabled(), false, "toggle can disable camera handoff on Hardcore")

	-- --- config rejects nonsense --------------------------------------------

	T.eq(Config:set("profile", "impossible"), false, "unknown profile rejected")
	T.eq(Config:set("not_a_key", true), false, "unknown key rejected")
	T.eq(Config:set("log_level", 3), false, "wrong-typed value rejected")
end
