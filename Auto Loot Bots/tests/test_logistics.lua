-- Auto Loot Bots :: unit tests for cooperative logistics planners

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("config.lua")
mock.load("logistics/staging.lua")
mock.load("logistics/redistribution.lua")

local ALB = _G.AutoLootBots
local S = ALB.staging
local RD = ALB.redistribution
local V = _G.Vector3

--=== staging ================================================================

T.test("should_stage only for long routes", function()
	T.falsy(S.should_stage(3000, { min_route = 8000 }))
	T.truthy(S.should_stage(9000, { min_route = 8000 }))
end)

T.test("progress_fraction measures how much closer a node is to the dest", function()
	-- start at x=0, dest at x=100, node at x=60 -> 60% closer
	T.near(S.progress_fraction(V(0, 0, 0), V(60, 0, 0), V(100, 0, 0)), 0.6)
end)

T.test("pick_point returns a forward node near the target fraction", function()
	local nodes = { V(0, 0, 0), V(25, 0, 0), V(50, 0, 0), V(75, 0, 0), V(100, 0, 0) }
	local pt = S.pick_point(nodes, V(100, 0, 0), { frac = 0.6, progress_min = 0.2 })
	T.truthy(pt)
	T.truthy(pt.x >= 50 and pt.x <= 75) -- around 60% of the way
end)

T.test("pick_point skips unsafe nodes", function()
	local nodes = { V(0, 0, 0), V(25, 0, 0), V(50, 0, 0), V(75, 0, 0), V(100, 0, 0) }
	-- mark the ~60% node (x=50/75) unsafe; expect a different forward node
	local pt = S.pick_point(nodes, V(100, 0, 0), {
		frac = 0.6, progress_min = 0.2,
		is_safe = function(p) return p.x ~= 75 and p.x ~= 50 end,
	})
	T.truthy(pt)
	T.truthy(pt.x ~= 75 and pt.x ~= 50)
end)

T.test("pick_point returns nil when no node makes enough progress", function()
	-- all interior nodes barely move toward the dest
	local nodes = { V(0, 0, 0), V(1, 0, 0), V(2, 0, 0), V(100, 0, 0) }
	local pt = S.pick_point(nodes, V(100, 0, 0), { frac = 0.5, progress_min = 0.5 })
	-- node index ~2 (x=1 or 2) gives <50% progress; endpoints excluded
	T.eq(pt, nil)
end)

T.test("pick_point needs at least three nodes", function()
	T.eq(S.pick_point({ V(0, 0, 0), V(1, 0, 0) }, V(1, 0, 0), {}), nil)
end)

--=== redistribution =========================================================

T.test("should_switch requires a real improvement past the margin", function()
	T.truthy(RD.should_switch(1000, 700, 0.8))  -- 700 < 800
	T.falsy(RD.should_switch(1000, 850, 0.8))   -- 850 > 800
end)

T.test("should_switch handles an unreachable current route", function()
	T.truthy(RD.should_switch(math.huge, 5000, 0.8))
	T.falsy(RD.should_switch(math.huge, math.huge, 0.8))
end)
