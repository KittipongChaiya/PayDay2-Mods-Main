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

T.test("tension: quiet crew at full health sits at neutral 0.5", function()
	C.reset()
	local st = TN.new()
	for _ = 1, 20 do
		st = TN.update(st, base_signals(), 0.5, C)
	end
	T.near(TN.score(st), 0.5, 0.01)
end)

T.test("tension: update never mutates its input state", function()
	C.reset()
	local st = TN.new()
	local before = {}
	for k, v in pairs(st) do before[k] = v end
	local st2 = TN.update(st, base_signals({ downs = 1 }), 0.5, C)
	T.neq(st, st2, "a new table is returned")
	for k, v in pairs(before) do
		T.eq(st[k], v, "input field changed: " .. k)
	end
end)

T.test("tension: a down pushes the score up (crew struggling)", function()
	C.reset()
	local st = TN.new()
	st = TN.update(st, base_signals(), 0.5, C)
	for _ = 1, 10 do
		st = TN.update(st, base_signals({ downs = 1, health_avg = 0.5 }), 0.5, C)
	end
	T.lt(0.55, TN.score(st))
end)

T.test("tension: per-assault downs counter resetting to 0 is not a negative delta", function()
	C.reset()
	local st = TN.new()
	st = TN.update(st, base_signals(), 0.5, C)              -- baseline: downs_seen = 0
	st = TN.update(st, base_signals({ downs = 2 }), 0.5, C) -- genuine delta of 2
	local high = TN.score(st)
	T.lt(0.5, high, "downs raised the score")
	-- vanilla resets _downs_during_assault at the next assault begin
	st = TN.update(st, base_signals({ downs = 0 }), 0.5, C)
	T.lte(0, st.recent_downs, "reset produced a negative recent-downs balance")
	T.lte(high - 0.02, TN.score(st), "reset must not be read as recovery spike")
end)

T.test("tension: sustained kill rate with healthy crew pulls the score down (dominance)", function()
	C.reset()
	local st = TN.new()
	local kills = 0
	for _ = 1, 40 do
		kills = kills + 1 -- 2 kills/second at dt 0.5
		st = TN.update(st, base_signals({ kills = kills, police = 10 }), 0.5, C)
	end
	T.lt(TN.score(st), 0.45)
end)

T.test("tension: losing players reads as pressure (custody proxy via peak)", function()
	C.reset()
	local st = TN.new()
	st = TN.update(st, base_signals({ alive_players = 4 }), 0.5, C)
	for _ = 1, 20 do
		st = TN.update(st, base_signals({ alive_players = 2, health_avg = 1.0 }), 0.5, C)
	end
	T.lt(0.55, TN.score(st))
end)

T.test("tension: nil health_avg contributes no pressure", function()
	C.reset()
	local st = TN.new()
	for _ = 1, 10 do
		st = TN.update(st, base_signals({ health_avg = nil }), 0.5, C)
	end
	T.near(TN.score(st), 0.5, 0.01)
end)

T.test("tension: score is always inside [0,1]", function()
	C.reset()
	local st = TN.new()
	for _ = 1, 50 do
		st = TN.update(st, base_signals({ downs = 50, health_avg = 0, alive_players = 0 }), 2, C)
	end
	T.lte(TN.score(st), 1)
	T.lte(0, TN.score(st))
end)
