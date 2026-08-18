local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({ "core/util.lua", "director/snapshot.lua" })
local SN = AAD.snapshot

T.test("snapshot: collects the full signals table from a healthy engine", function()
	local managers = mock.make_managers({
		players = { mock.make_player(0.8), mock.make_player(0.6) },
		downs = 1,
		kills = 42,
		enemies = { a = {}, b = {}, c = {} },
	})
	local s = SN.collect(managers)
	T.truthy(s)
	T.eq(s.alive_players, 2)
	T.near(s.health_avg, 0.7)
	T.eq(s.downs, 1)
	T.eq(s.kills, 42)
	T.eq(s.police, 3)
end)

T.test("snapshot: nil managers root means nil (dormancy)", function()
	T.eq(SN.collect(nil), nil)
end)

T.test("snapshot: any missing manager means nil", function()
	local m = mock.make_managers({})
	m.statistics = nil
	T.eq(SN.collect(m), nil)
	m = mock.make_managers({})
	m.groupai = nil
	T.eq(SN.collect(m), nil)
	m = mock.make_managers({})
	m.enemy = nil
	T.eq(SN.collect(m), nil)
end)

T.test("snapshot: a groupai state without the expected methods means nil", function()
	local m = mock.make_managers({})
	local broken = {}
	function m.groupai:state() return broken end
	T.eq(SN.collect(m), nil)
end)

T.test("snapshot: dead units and units without health_ratio are skipped", function()
	local m = mock.make_managers({
		players = {
			mock.make_player(0.5),        -- readable
			mock.make_player(nil),        -- husk: no health_ratio method
			mock.make_player(0.9, false), -- alive() fails
		},
	})
	local s = SN.collect(m)
	T.near(s.health_avg, 0.5, 1e-6, "only the readable unit counts")
end)

T.test("snapshot: no readable units gives health_avg nil, not zero", function()
	local m = mock.make_managers({ players = { mock.make_player(nil) } })
	local s = SN.collect(m)
	T.eq(s.health_avg, nil)
end)

T.test("snapshot: malformed engine returns are nil, not errors", function()
	local m = mock.make_managers({})
	local state = m.groupai:state()
	function state:all_player_criminals() return true end
	T.eq(SN.collect(m), nil, "non-table player list")
	m = mock.make_managers({})
	state = m.groupai:state()
	function state:num_alive_players() return "4" end
	T.eq(SN.collect(m), nil, "non-number alive count")
	m = mock.make_managers({})
	function m.enemy:all_enemies() return nil end
	T.eq(SN.collect(m), nil, "nil enemies table")
end)

T.test("snapshot: health ratios are clamped into [0,1]", function()
	local m = mock.make_managers({ players = { mock.make_player(1.7) } })
	T.near(SN.collect(m).health_avg, 1)
end)
