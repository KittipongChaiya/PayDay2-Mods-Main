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
-- for a bot; it only redirects genuinely idle ones. Utility is capped below
-- hold_cover's ceiling (35 against 45): the two can be comparable at moderate
-- danger, but as a bot's own spot gets genuinely hot hold_cover's utility
-- climbs past this cap, so getting out of fire still tends to win over
-- finding angles.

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

-- A point's worth WITHOUT the sightline term: ground advantage rewarded,
-- danger penalised. This is the cheap half of the score -- both inputs come
-- from fields the intel layer already computed, no raycast involved.
function PO.base_score(pos, evaluate)
	local danger = evaluate.danger(pos) or 0
	local advantage = evaluate.advantage(pos) or 0
	return advantage * 10 - danger * 5
end

-- One point's full worth as a firing position. The sightline reward sits on
-- top of the base score; the weights make a clear sightline worth crossing
-- half the advantage scale for, which is the tuning playtests will move.
-- CALLING THIS PROBES A SIGHTLINE -- it belongs on the few candidates the
-- two-phase election below shortlists, never on a whole ring.
function PO.spot_score(pos, evaluate)
	local sees = evaluate.sees_focus(pos) and 25 or 0
	return PO.base_score(pos, evaluate) + sees
end

-- Phase one: acceptable candidates ordered by base score, best first. A point
-- at or above `danger_limit` is not ranked low -- it is out of the contest,
-- because "the open ground has the best angles" is true in every firefight
-- and must never win. Ties keep candidate order, so the same inputs always
-- rank the same way.
function PO.rank(candidates, evaluate, opts)
	local limit = (opts and opts.danger_limit) or 2.0
	local ranked = {}
	for i = 1, #candidates do
		local p = candidates[i]
		if (evaluate.danger(p) or 0) < limit then
			ranked[#ranked + 1] = { pos = p, score = PO.base_score(p, evaluate), i = i }
		end
	end
	table.sort(ranked, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return a.i < b.i
	end)
	return ranked
end

-- Phase two: the best acceptable candidate, or nil. Sightlines are probed
-- ONLY for the top `probe_limit` of the ranking -- each probe is a real
-- raycast against the mod-wide LOS budget (los_budget, 8 per scan), and a
-- full ring of probes from one bot would starve every other visibility
-- consumer for the whole scan. Among the probed few the sightline bonus
-- still decides, so a spot that can shoot beats a blind one as before.
function PO.best_position(candidates, evaluate, opts)
	local ranked = PO.rank(candidates, evaluate, opts)
	local probes = (opts and opts.probe_limit) or 3
	if probes > #ranked then probes = #ranked end
	local best, best_score
	for i = 1, probes do
		local r = ranked[i]
		local score = r.score + (evaluate.sees_focus(r.pos) and 25 or 0)
		if not best_score or score > best_score then
			best, best_score = r.pos, score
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
		-- Fails CLOSED, unlike the shared capability gate in BH._enabled (which
		-- fails OPEN so survival keeps running through a broken lookup): firing
		-- positions are an enhancement, and an enhancement that cannot verify
		-- its mandate stands down -- the same rule the brain's targeting gate
		-- follows. No registry at all also reads as no mandate.
		enabled = function()
			local ok, serves = pcall(function()
				return ALB.combat_ai:serves("advanced_positioning")
			end)
			return (ok and serves) and true or false
		end,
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
				probe_limit = ALB.C.combat_position_probes or 3,
			})
			if not best then return 0 end
			-- Moving costs a walk under fire, so the new spot has to beat where
			-- the bot already stands by a real margin, not on paper. This is the
			-- one sightline probe spent OUTSIDE the shortlist: the bot's current
			-- spot must be scored on the same terms as the challengers.
			local here = PO.spot_score(bpos, evaluate)
			if score <= here + 10 then return 0 end
			slot[key] = best
			return math.min(ALB.C.combat_position_utility or 35,
				15 + (score - here))
		end,
		act = function(bot, ctx)
			local key = bot:key()
			local pos = scratch(ctx, "_firing")[key]
			if not pos then return false end
			-- Anti-stacking, mirroring the survival behaviours' claims pattern:
			-- the candidate ring is centred on each bot, but two bots' elections
			-- can still land on the same spot (an ally's position is a candidate
			-- for everyone). Claims live on the scan context, keyed BY BOT so a
			-- bot re-resolving in one scan replaces its own claim instead of
			-- being pushed away from where it just decided to stand -- and they
			-- expire with the scan, no registry to keep consistent.
			local claims = scratch(ctx, "_firing_claims")
			local others = {}
			for k, p in pairs(claims) do
				if k ~= key then others[#others + 1] = p end
			end
			local dest = ALB.placement and ALB.placement.separate(pos, others,
				{ gap = ALB.C.behavior_cover_gap or 300 }) or pos
			claims[key] = dest
			return ALB.behavior:_reposition(bot, dest, COMBAT_MOVE)
		end,
	})
end

return PO
