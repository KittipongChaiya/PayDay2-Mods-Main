local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({ "core/util.lua", "config.lua", "director/tension.lua" })
local TN = AAD.tension
local C = AAD.config

local function base_signals(over)
	local s = { alive_players = 4, health_avg = 1.0, downs = 0, kills = 0, police = 0 }
	for k, v in pairs(over or {}) do s[k] = v end
	return s
end

local function drive_to(st, target_over, ticks)
	for _ = 1, ticks do
		st = TN.update(st, base_signals(target_over), 0.5, C)
	end
	return st
end

T.test("zone: starts neutral and stays neutral inside the band", function()
	C.reset()
	local st = TN.new()
	st = drive_to(st, {}, 10)
	T.eq(TN.zone(st), "neutral")
end)

T.test("zone: crossing band_hi enters high", function()
	C.reset()
	local st = TN.new()
	-- Baseline tick first so downs_seen is 0 and the downs = 3 that follows
	-- registers as a genuine delta (a fresh state treats the first observed
	-- counter value as its baseline).
	st = TN.update(st, base_signals(), 0.5, C)
	st = drive_to(st, { downs = 3, health_avg = 0.2, alive_players = 2 }, 40)
	T.lt(C.get("band_hi"), TN.score(st))
	T.eq(TN.zone(st), "high")
end)

T.test("zone: high releases only past the hysteresis margin", function()
	C.reset()
	local st = TN.new()
	-- Baseline tick first so the downs = 3 drive genuinely accumulates a
	-- recent-downs balance (see the entry test above).
	st = TN.update(st, base_signals(), 0.5, C)
	st = drive_to(st, { downs = 3, health_avg = 0.2, alive_players = 2 }, 40)
	T.eq(TN.zone(st), "high")
	-- recover until the score is just under band_hi but above band_hi - margin
	-- (bounded so a retuning that traps the score above band_hi FAILS the
	-- suite instead of hanging it)
	local hi, margin = C.get("band_hi"), C.get("band_margin")
	local guard = 0
	while TN.score(st) > hi do
		st = TN.update(st, base_signals(), 0.5, C)
		guard = guard + 1
		T.lt(guard, 5000, "score never recovered below band_hi")
	end
	if TN.score(st) > hi - margin then
		T.eq(TN.zone(st), "high", "still high inside the margin")
	end
	-- Full recovery releases it. How long that takes depends on the
	-- accumulated recent-downs balance decaying on the 90 s window AND on
	-- how many recovery ticks the while-loop above already consumed, so no
	-- exact tick count is stable against tuning changes. 800 ticks is
	-- deliberate over-provision: enough for the score to converge to ~0.5
	-- under any plausible retuning of the decay window or band edges.
	st = drive_to(st, {}, 800)
	T.eq(TN.zone(st), "neutral")
end)

T.test("zone: crossing band_lo enters low and releases symmetrically", function()
	C.reset()
	local st = TN.new()
	local kills = 0
	for _ = 1, 200 do
		kills = kills + 1
		st = TN.update(st, base_signals({ kills = kills, police = 10 }), 0.5, C)
	end
	T.lt(TN.score(st), C.get("band_lo"))
	T.eq(TN.zone(st), "low")
	st = drive_to(st, {}, 400)
	T.eq(TN.zone(st), "neutral")
end)

T.test("asymmetry: worsening moves the score further than improving in equal time", function()
	C.reset()
	-- 10 seconds of drowning from neutral vs 10 seconds of dominating from
	-- neutral: the ease direction (alpha_ease) must travel further than the
	-- ramp direction (alpha_ramp).
	local up = TN.new()
	for _ = 1, 20 do
		up = TN.update(up, base_signals({ downs = 3, health_avg = 0, alive_players = 2 }), 0.5, C)
	end
	local rise = TN.score(up) - 0.5

	local down = TN.new()
	local kills = 0
	for _ = 1, 20 do
		kills = kills + 1 -- 2 kills/second at dt 0.5
		down = TN.update(down, base_signals({ kills = kills, police = 10 }), 0.5, C)
	end
	local fall = 0.5 - TN.score(down)

	T.lt(0, rise, "drowning raises the score")
	T.lt(0, fall, "dominating lowers the score")
	T.lt(fall, rise, "easing responds faster than ramping")
end)

T.test("determinism: identical input sequences give identical scores", function()
	C.reset()
	local function run()
		local st = TN.new()
		for i = 1, 30 do
			st = TN.update(st, base_signals({ downs = i % 3, kills = i * 2, police = 5, health_avg = 0.7 }), 0.5, C)
		end
		return TN.score(st)
	end
	T.eq(run(), run())
end)
