-- Auto Loot Bots :: unit tests for the cost model, predictor and reservation

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("sensors.lua")
mock.load("nav.lua")
mock.load("scheduler.lua") -- provides ALB.scoring used by the cost model
mock.load("planning/assignment_solver.lua")
mock.load("planning/cost_model.lua")
mock.load("planning/predictor.lua")
mock.load("managers/reservation.lua")

local ALB = _G.AutoLootBots

--=== cost model ==============================================================

T.test("pair_cost is the negated score (lower cost = better pairing)", function()
	local bag = { value = 10000, carry_id = "money", _dest = { kind = "area" } }
	local ctx = { loud = false }
	local score = ALB.scoring.score(bag, 5000, true, ctx)
	local cost = ALB.cost_model.pair_cost(bag, 5000, true, ctx, 0)
	T.near(cost, -score)
end)

T.test("congestion increases cost (discourages piling on a drop-off)", function()
	local bag = { value = 10000, carry_id = "money", _dest = { kind = "area" } }
	local ctx = { loud = false }
	ALB.settings.w_congestion = 0.5
	local c0 = ALB.cost_model.pair_cost(bag, 5000, true, ctx, 0)
	local c3 = ALB.cost_model.pair_cost(bag, 5000, true, ctx, 3)
	T.truthy(c3 > c0, "more congestion should cost more")
	T.near(c3 - c0, 0.5 * 3)
end)

--=== predictor ==============================================================

T.test("eta_free scales route length by speed", function()
	T.near(ALB.predictor.eta_free(4000, 400), 10)
end)

T.test("min_eta returns the soonest (huge when none)", function()
	T.eq(ALB.predictor.min_eta({}), math.huge)
	T.near(ALB.predictor.min_eta({ 5, 2, 9 }), 2)
end)

T.test("should_defer only holds long hauls when a bot frees soon", function()
	local opts = { horizon = 3, long_route = 8000 }
	T.truthy(ALB.predictor.should_defer(9000, 2, opts))  -- long + soon-free
	T.falsy(ALB.predictor.should_defer(9000, 5, opts))   -- nobody free soon
	T.falsy(ALB.predictor.should_defer(3000, 1, opts))   -- short haul, just do it
end)

--=== reservation congestion =================================================

T.test("build_congestion counts active jobs per drop-off area", function()
	ALB.jobs = { by_bot = {
		b1 = { dest = { nav = { nav_seg = 7 } } },
		b2 = { dest = { nav = { nav_seg = 7 } } },
		b3 = { dest = { nav = { nav_seg = 9 } } },
		b4 = { dest = nil }, -- still fetching; no destination yet
	} }
	local map = ALB.reservation:build_congestion()
	T.eq(map["seg:7"], 2)
	T.eq(map["seg:9"], 1)
	T.eq(ALB.reservation.congestion_of(map, { nav = { nav_seg = 7 } }), 2)
	T.eq(ALB.reservation.congestion_of(map, { nav = { nav_seg = 1 } }), 0)
end)

T.test("reservation facade delegates to the v2 assignment index", function()
	-- The assignment index (ALB.assignment) is created by jobs.lua.
	mock.load("jobs.lua")
	ALB.reservation:reserve("bagK", "botK")
	T.truthy(ALB.reservation:is_bag_reserved("bagK"))
	T.eq(ALB.reservation:reserver_of("bagK"), "botK")
	ALB.reservation:release_bag("bagK")
	T.falsy(ALB.reservation:is_bag_reserved("bagK"))
end)
