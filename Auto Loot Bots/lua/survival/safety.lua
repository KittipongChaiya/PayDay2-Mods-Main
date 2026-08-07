-- Auto Loot Bots :: survival primitives (v5.7)
--
-- CATEGORY 2, AND NOTHING ELSE. This module answers exactly one kind of question:
-- "how does a bot avoid dying while it does its job". It knows about danger as a
-- scalar field and about where its own crew is standing. It does not know what an
-- enemy is, cannot name one, and has no way to select or prioritise a target --
-- and a boundary test asserts that it never learns.
--
-- WHY THE NAME MATTERS. Until v5.7 these helpers lived in combat.lua, and the
-- filename was doing real damage: it made "move away from the shooting" and
-- "decide how to shoot back" look like one subsystem. They are not. The first is
-- required for a loot bot to finish a haul and belongs here permanently; the
-- second is a combat AI's job and Auto Loot Bots delegates it. Two categories in
-- one namespace is how the mod ended up owning combat decisions it never set out
-- to make.
--
-- WHAT "RETREAT" MEANS HERE, precisely, because the word is overloaded. This is
-- EMERGENCY retreat: of the places a bot could stand, go to the least dangerous
-- one. It is a scalar comparison over candidate points. It is NOT tactical cover
-- evaluation -- no line of fire, no angles, no sightlines to an enemy, no notion
-- of a position being good to shoot FROM. A combat AI that owns the `retreat`
-- capability replaces this with something that does consider those things, and
-- that is the correct outcome.
--
-- Pure: the danger reading is INJECTED as a function rather than read from a map,
-- so the caller states which question it is asking and every branch here is
-- unit-tested headless.

local ALB = _G.AutoLootBots

ALB.survival = ALB.survival or {}
local SV = ALB.survival

-- The crew's centre of mass. nil for an empty set.
--
-- Component arithmetic rather than mvector3, so this works identically on engine
-- positions and on the plain tables a caller may have built.
function SV.crew_centre(positions)
	local n = #(positions or {})
	if n == 0 then return nil end
	local sx, sy, sz = 0, 0, 0
	for i = 1, n do
		local p = positions[i]
		sx = sx + (p.x or 0)
		sy = sy + (p.y or 0)
		sz = sz + (p.z or 0)
	end
	return Vector3(sx / n, sy / n, sz / n)
end

-- How far `pos` is from the crew's centre. nil when there is no centre to measure
-- against -- distinct from zero, which would read as "right on top of them".
function SV.isolation(pos, centre)
	if not pos or not centre then return nil end
	return mvector3.distance(pos, centre)
end

-- Is a bot far enough from the crew to count as alone?
function SV.is_isolated(pos, centre, threshold)
	local d = SV.isolation(pos, centre)
	if d == nil then return false end
	return d > (threshold or 0)
end

-- The safest point among `points` that is within opts.max_dist of `anchor`.
--
-- Scores each candidate by its danger (from danger_fn) plus an optional proximity
-- penalty (opts.proximity_weight * distance-to-anchor) to break danger ties toward
-- closer ground. Returns the point and its score, or nil when none is in reach.
--
-- The proximity term is a distance preference, not a tactic: given two equally
-- dangerous places to stand, the nearer one is reached sooner and spends less time
-- in the open getting there.
function SV.retreat_point(points, danger_fn, anchor, opts)
	opts = opts or {}
	local max_dist = opts.max_dist
	local pw = opts.proximity_weight or 0
	local best, best_score = nil, math.huge
	for i = 1, #(points or {}) do
		local p = points[i]
		local within, prox = true, 0
		if anchor then
			local d = mvector3.distance(p, anchor)
			if max_dist and d > max_dist then within = false end
			prox = d * pw
		end
		if within then
			local danger = (danger_fn and danger_fn(p)) or 0
			local score = danger + prox
			if score < best_score then
				best_score = score
				best = p
			end
		end
	end
	if not best then return nil end
	return best, best_score
end

-- Is moving from `here` to `there` actually an improvement?
--
-- Stated as its own function because the answer must be strict: a bot that
-- relocates to somewhere merely as dangerous has spent time in the open for
-- nothing, and with equal danger everywhere it would relocate forever.
function SV.is_safer(here_danger, there_danger)
	return (there_danger or 0) < (here_danger or 0)
end

return SV
