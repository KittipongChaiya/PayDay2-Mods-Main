-- Auto Loot Bots :: combat positioning -- firing positions for a fighting crew (v5.8)
--
-- The Crew Combat Brain's answer to "where should this bot stand". Distinct
-- from survival's hold_cover on exactly the line the boundary tests draw:
-- hold_cover compares a danger scalar and knows nothing about enemies; this
-- module asks for a sightline to the crew focus target, which makes it combat
-- and puts it here, under the brain, behind the advanced_positioning
-- capability an external provider can take away.
--
-- It rides the existing behaviour manager -- same gentle objectives, same
-- availability gate, same suspension respect -- so it can never fight vanilla
-- for a bot; it only redirects genuinely idle ones. Utility is capped BELOW
-- hold_cover: a bot standing in fire gets out of it first and finds angles
-- second.

local ALB = _G.AutoLootBots

ALB.combat_positioning = ALB.combat_positioning or {}
local PO = ALB.combat_positioning

-- Eye height added to both ends of a sightline probe: two points on the floor
-- see each other through every waist-high railing a standing shooter shoots over.
local EYE_HEIGHT = 150

--============================================================================
-- pure election
--============================================================================

-- `n` points on a circle around `center`. Component-wise construction -- the
-- headless mock's Vector3 carries no operator overloads.
function PO.ring(center, radius, n)
	local out = {}
	n = n or 8
	for i = 0, n - 1 do
		local a = (i / n) * 2 * math.pi
		out[#out + 1] = _G.Vector3(
			center.x + math.cos(a) * radius,
			center.y + math.sin(a) * radius,
			center.z)
	end
	return out
end

-- One point's worth as a firing position. Ground advantage and a sightline
-- reward, danger a penalty; the weights make a clear sightline worth crossing
-- half the advantage scale for, which is the tuning playtests will move.
function PO.spot_score(pos, evaluate)
	local danger = evaluate.danger(pos) or 0
	local advantage = evaluate.advantage(pos) or 0
	local sees = evaluate.sees_focus(pos) and 25 or 0
	return advantage * 10 - danger * 5 + sees
end

-- The best acceptable candidate, or nil. A point at or above `danger_limit` is
-- not ranked low -- it is out of the contest, because "the open ground has the
-- best angles" is true in every firefight and must never win.
function PO.best_position(candidates, evaluate, opts)
	local limit = (opts and opts.danger_limit) or 2.0
	local best, best_score
	for i = 1, #candidates do
		local p = candidates[i]
		if (evaluate.danger(p) or 0) < limit then
			local score = PO.spot_score(p, evaluate)
			if not best_score or score > best_score then
				best, best_score = p, score
			end
		end
	end
	return best, best_score
end

--============================================================================
-- the behaviour descriptor (engine-facing)
--============================================================================

local function scratch(ctx, name)
	ctx[name] = ctx[name] or {}
	return ctx[name]
end

-- Live crew positions other than `bot` -- same gathering the survival
-- behaviours use, local here because theirs is private to their module.
local function crew_positions(ctx, bot)
	local out = {}
	for _, list in ipairs({ ctx.allies or {}, ctx.players or {} }) do
		for _, u in ipairs(list) do
			if ALB.util.is_alive(u) and u ~= bot then out[#out + 1] = u:position() end
		end
	end
	return out
end

local function eye(p)
	return _G.Vector3(p.x, p.y, p.z + EYE_HEIGHT)
end

local COMBAT_MOVE = { haste = "run" }

if ALB.behavior and ALB.behavior.register_behavior then
	ALB.behavior:register_behavior({
		id = "combat_position",
		setting = "behavior_combat_position",
		capability = "advanced_positioning",
		can_run = function(_bot, ctx)
			return ctx.loud
				and ALB.danger ~= nil and ALB.danger.elevated()
				and ALB.combat_brain ~= nil and ALB.combat_brain:master_enabled()
		end,
		utility = function(bot, ctx)
			local focus = ALB.combat_brain and ALB.combat_brain:focus()
			local slot = scratch(ctx, "_firing")
			local key = bot:key()
			slot[key] = nil
			if not (focus and focus.pos and ALB.danger) then return 0 end
			local bpos = bot:position()
			local evaluate = {
				danger = function(p) return ALB.danger.at(p) end,
				advantage = function(p) return ALB.danger.advantage_at(p) end,
				-- Unknown sightlines count as blind: a bot must not be marched
				-- somewhere on the promise of an angle nobody has verified.
				sees_focus = function(p)
					return ALB.danger.clear(eye(p), eye(focus.pos), false)
				end,
			}
			local candidates = PO.ring(bpos,
				ALB.C.combat_position_ring or 800, 8)
			for _, p in ipairs(crew_positions(ctx, bot)) do
				candidates[#candidates + 1] = p
			end
			local best, score = PO.best_position(candidates, evaluate, {
				danger_limit = ALB.C.combat_position_danger_limit or 2.0,
			})
			if not best then return 0 end
			-- Moving costs a walk under fire, so the new spot has to beat where
			-- the bot already stands by a real margin, not on paper.
			local here = PO.spot_score(bpos, evaluate)
			if score <= here + 10 then return 0 end
			slot[key] = best
			return math.min(ALB.C.combat_position_utility or 35,
				15 + (score - here))
		end,
		act = function(bot, ctx)
			local pos = scratch(ctx, "_firing")[bot:key()]
			if not pos then return false end
			return ALB.behavior:_reposition(bot, pos, COMBAT_MOVE)
		end,
	})
end

return PO
