-- Auto Loot Bots :: optimal assignment solver (v3 planning)
--
-- Solves the bot <-> bag assignment as a minimum-cost bipartite matching, giving
-- the GLOBALLY optimal set of assignments each scan -- an improvement over v2's
-- greedy "best pair, remove, repeat", which can be locally optimal yet globally
-- worse (a greedy first pick can block a better overall pairing).
--
-- Core is the O(n^3) Hungarian (Kuhn-Munkres) algorithm on a square matrix; a
-- rectangular wrapper pads to square with neutral dummies so any number of bots
-- and bags is handled, and forbidden (unreachable) pairs are priced out. Pure and
-- unit-tested against a brute-force optimum, so the scheduler can trust it.

local ALB = _G.AutoLootBots

ALB.solver = ALB.solver or {}
local solver = ALB.solver

-- Cost of a padded dummy cell: larger than any real reachable pair (so real work
-- is always preferred) but smaller than a forbidden pair (so an unreachable real
-- pair is left unassigned rather than forced).
solver.DUMMY = 1e6
-- Cost marking an impossible (unreachable) pair.
solver.FORBID = 1e9

-- Hungarian algorithm: minimum-cost perfect matching of an n x n cost matrix
-- (1-indexed, all entries finite). Returns { assign, total } where assign[i] = j
-- is the column matched to row i. Standard potentials/augmenting-path form.
function solver.hungarian(cost, n)
	local INF = math.huge
	local u, v, p, way = {}, {}, {}, {}
	for i = 0, n do u[i] = 0; v[i] = 0; p[i] = 0; way[i] = 0 end
	for i = 1, n do
		p[0] = i
		local j0 = 0
		local minv, used = {}, {}
		for j = 0, n do minv[j] = INF; used[j] = false end
		repeat
			used[j0] = true
			local i0 = p[j0]
			local delta, j1 = INF, nil
			for j = 1, n do
				if not used[j] then
					local cur = cost[i0][j] - u[i0] - v[j]
					if cur < minv[j] then minv[j] = cur; way[j] = j0 end
					if minv[j] < delta then delta = minv[j]; j1 = j end
				end
			end
			for j = 0, n do
				if used[j] then
					u[p[j]] = u[p[j]] + delta
					v[j] = v[j] - delta
				else
					minv[j] = minv[j] - delta
				end
			end
			j0 = j1
		until p[j0] == 0
		repeat
			local j1 = way[j0]
			p[j0] = p[j1]
			j0 = j1
		until j0 == 0
	end
	local assign = {}
	for j = 1, n do
		if p[j] ~= 0 then assign[p[j]] = j end
	end
	local total = 0
	for i = 1, n do total = total + cost[i][assign[i]] end
	return { assign = assign, total = total }
end

-- Rectangular wrapper. `matrix` is a (rows x cols) table of finite costs; use
-- solver.FORBID for impossible pairs. Pads to square with solver.DUMMY, solves,
-- and returns only the real, reachable matches: a list of { row, col, cost }.
function solver.min_cost_assign(matrix, rows, cols)
	if rows <= 0 or cols <= 0 then return {} end
	local n = math.max(rows, cols)
	local cost = {}
	for i = 1, n do
		cost[i] = {}
		for j = 1, n do
			if i <= rows and j <= cols then
				cost[i][j] = matrix[i][j]
			else
				cost[i][j] = solver.DUMMY
			end
		end
	end
	local res = solver.hungarian(cost, n)
	local out = {}
	for i = 1, rows do
		local j = res.assign[i]
		if j and j <= cols and matrix[i][j] < solver.DUMMY then
			out[#out + 1] = { row = i, col = j, cost = matrix[i][j] }
		end
	end
	return out
end
