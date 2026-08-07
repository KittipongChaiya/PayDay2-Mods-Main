-- Auto Loot Bots :: unit tests for the optimal assignment solver

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("planning/assignment_solver.lua")

local solver = _G.AutoLootBots.solver

-- Brute-force minimum-cost perfect matching of a square matrix (n! search).
local function brute(cost, n)
	local best = math.huge
	local used = {}
	local function rec(i, sum)
		if sum >= best then return end
		if i > n then best = sum; return end
		for j = 1, n do
			if not used[j] then
				used[j] = true
				rec(i + 1, sum + cost[i][j])
				used[j] = false
			end
		end
	end
	rec(1, 0)
	return best
end

-- Deterministic pseudo matrix generator (no RNG needed).
local function gen(n, seed)
	local m = {}
	for i = 1, n do
		m[i] = {}
		for j = 1, n do
			m[i][j] = (i * 7 + j * 13 + i * j * 5 + seed * 3) % 19
		end
	end
	return m
end

T.test("hungarian matches brute force across sizes and seeds", function()
	for n = 1, 6 do
		for seed = 0, 4 do
			local m = gen(n, seed)
			local res = solver.hungarian(m, n)
			T.eq(res.total, brute(m, n), "n=" .. n .. " seed=" .. seed)
		end
	end
end)

T.test("hungarian handles negative costs (score->cost)", function()
	local m = { { -5, -1 }, { -2, -9 } }
	local res = solver.hungarian(m, 2)
	-- optimal is (1->1)+(2->2) = -14, better than (1->2)+(2->1) = -3
	T.eq(res.total, -14)
	T.eq(res.assign[1], 1)
	T.eq(res.assign[2], 2)
end)

T.test("hungarian beats greedy where greedy is suboptimal", function()
	-- Greedy picks the global min cell (1,1)=1, forcing (2,2)=100 -> total 101.
	-- Optimal is (1,2)=2 + (2,1)=2 -> 4.
	local m = { { 1, 2 }, { 2, 100 } }
	local res = solver.hungarian(m, 2)
	T.eq(res.total, 4)
	T.eq(res.assign[1], 2)
	T.eq(res.assign[2], 1)
end)

T.test("rectangular: more bots than bags leaves surplus unassigned", function()
	-- 3 bots, 2 bags. Every bot cheap for both; two best pairs assigned.
	local m = { { -10, -1 }, { -2, -8 }, { -3, -3 } }
	local out = solver.min_cost_assign(m, 3, 2)
	T.eq(#out, 2) -- only two bags to give out
	local rows = {}
	for _, x in ipairs(out) do rows[x.row] = x.col end
	-- optimal: bot1->bag1 (-10), bot2->bag2 (-8)
	T.eq(rows[1], 1)
	T.eq(rows[2], 2)
end)

T.test("rectangular: more bags than bots assigns every bot once", function()
	local m = { { -5, -9, -1 }, { -8, -2, -3 } }
	local out = solver.min_cost_assign(m, 2, 3)
	T.eq(#out, 2)
end)

T.test("forbidden pairs are never assigned", function()
	-- bot 1 can only reach bag 2; bot 2 can only reach bag 1.
	local m = {
		{ solver.FORBID, -3 },
		{ -4, solver.FORBID },
	}
	local out = solver.min_cost_assign(m, 2, 2)
	T.eq(#out, 2)
	for _, x in ipairs(out) do
		T.truthy(m[x.row][x.col] < solver.DUMMY, "assigned a forbidden pair")
	end
end)

T.test("a bot with only forbidden options is left unassigned", function()
	local m = {
		{ -5, -2 },
		{ solver.FORBID, solver.FORBID },
	}
	local out = solver.min_cost_assign(m, 2, 2)
	T.eq(#out, 1)
	T.eq(out[1].row, 1)
end)

T.test("empty problems return no assignments", function()
	T.eq(#solver.min_cost_assign({}, 0, 0), 0)
	T.eq(#solver.min_cost_assign({ {} }, 1, 0), 0)
end)
