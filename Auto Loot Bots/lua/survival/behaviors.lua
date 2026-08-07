-- Auto Loot Bots :: survival behaviours (v5.7)
--
-- The two things a loot bot must be able to do to stay alive long enough to
-- finish a haul: get out of a dangerous spot, and not be left standing alone.
-- Both act ONLY on genuinely idle bots, both only issue the gentle repositioning
-- objective from managers/behavior.lua (which yields to threats and respects the
-- vanilla availability gate), and both are outranked by looting (100) and
-- reviving (90). They stay silent -- utility 0 -- unless the fight is genuinely
-- hot, so a calm heist looks exactly as it did before they existed.
--
-- THESE ARE NOT COMBAT BEHAVIOURS, which is why they are here and not under a
-- provider. Neither one selects a target, evaluates a firing position, or decides
-- to engage anything. They move a bot away from danger and toward its crew. That
-- is the minimum a logistics mod needs in order to be a logistics mod at all, and
-- Auto Loot Bots keeps it whether or not a combat AI is installed.
--
-- WHAT AN EXTERNAL COMBAT AI DOES TO THEM. Each descriptor declares the capability
-- it serves. A provider that claims `retreat` replaces the first one and nothing
-- else; a provider that claims `regroup` replaces the second and nothing else. A
-- provider that claims neither -- one that only knows how to shoot -- leaves both
-- running, which is the right answer: it fights, and Auto Loot Bots keeps its bots
-- alive and its bags moving.
--
-- Descriptor ids and setting keys are unchanged from v5.6 (`hold_cover`,
-- `regroup`, `behavior_hold_cover`, `behavior_regroup`), so a player's saved
-- settings and any muscle memory about the options page survive the move.

local ALB = _G.AutoLootBots
local BH = ALB.behavior

local function scratch(ctx, name)
	ctx[name] = ctx[name] or {}
	return ctx[name]
end

-- Live positions of the crew (allies + players) other than `bot`.
local function crew_positions(ctx, bot)
	local out = {}
	for _, list in ipairs({ ctx.allies or {}, ctx.players or {} }) do
		for _, u in ipairs(list) do
			if ALB.util.is_alive(u) and u ~= bot then out[#out + 1] = u:position() end
		end
	end
	return out
end

-- Keys of every AI teammate, so a bot can work out which slot on the ring is its
-- own. Guarded per unit: one unreadable key costs that bot its slot, not the whole
-- spread.
local function bot_keys(ctx)
	local out = {}
	local snap = ctx.world
	local bots = (snap and snap.team and snap.team.bots) or ctx.allies or {}
	for _, u in ipairs(bots) do
		local ok, k = pcall(function() return u:key() end)
		if ok and k ~= nil then out[#out + 1] = k end
	end
	return out
end

-- Give each bot its own destination, in two layers.
--
-- First the deterministic ring: the bot's slot follows its key, so once the crew
-- composition settles the target stops moving. That handles the common case --
-- everyone agreeing on one point -- without any shared state.
--
-- Then the claim check, because the ring alone is not enough: two bots can pick
-- BASE points that happen to land near each other, and the navmesh will snap both
-- into the same spot. Claims live on the scan context, so they expire on their own
-- each scan and there is no registry to keep consistent.
local function spread_for(bot, ctx, pos)
	if not pos or not ALB.placement then return pos end
	local ok, key = pcall(function() return bot:key() end)
	if not ok then return pos end

	-- Named `dest`, not `target`. In a survival module a "target" reads as an enemy,
	-- and this is a place to stand -- the boundary test in
	-- tests/test_contract_boundary.lua enforces that distinction, because the day
	-- these two ideas share a word is the day they start sharing code.
	local keys = bot_keys(ctx)
	local dest = pos
	if #keys > 1 then
		dest = ALB.placement.spread_point(pos, ALB.placement.spread_index(key, keys),
			#keys, ALB.C.behavior_cover_spread or 300)
	end

	-- Claims are keyed BY BOT, not appended to a list: a bot that resolves its
	-- destination twice in one scan must replace its own claim rather than be
	-- pushed away from where it just decided to stand.
	local claims = scratch(ctx, "_claimed_points")
	local others = {}
	for k, p in pairs(claims) do
		if k ~= key then others[#others + 1] = p end
	end
	-- `separate` only asks "is this clear of every claim", so the order `others`
	-- happens to come out in cannot change the answer; the candidate search itself
	-- is a fixed sequence.
	dest = ALB.placement.separate(dest, others,
		{ gap = ALB.C.behavior_cover_gap or 300 })
	claims[key] = dest
	return dest
end

-- Survival repositioning RUNS. Slow-walking out of danger keeps the bot exposed
-- for longer and reads as indecision; the support roles keep the gentle walk they
-- were tuned with.
local SURVIVAL_MOVE = { haste = "run" }

local function elevated()
	return ALB.danger ~= nil and ALB.danger.elevated()
end

-- hold_cover: an idle bot standing in a dangerous spot relocates to the safest
-- nearby crew position -- out of the open, toward friendly guns.
--
-- "Safest nearby crew position" is the whole algorithm. It compares a danger
-- scalar at a handful of points the crew is already standing on. There is no
-- sightline check, no angle to an enemy, and no concept of a position being good
-- to shoot from -- which is precisely the line between this and cover evaluation.
BH:register_behavior({
	id = "hold_cover",
	setting = "behavior_hold_cover",
	capability = "retreat",
	can_run = function(_bot, ctx) return ctx.loud and elevated() end,
	utility = function(bot, ctx)
		if not (ALB.danger and ALB.survival) then return 0 end
		local bpos = bot:position()
		-- The INSTANTANEOUS reading, not the sustained one: a bot decides whether to
		-- move out of where it is standing, and that has to follow what is there now
		-- rather than what was there a moment ago.
		local here = ALB.danger.at(bpos)
		local threshold = ALB.C.behavior_cover_danger or 1.5
		if here < threshold then scratch(ctx, "_cover")[bot:key()] = nil; return 0 end
		local points = crew_positions(ctx, bot)
		if #points == 0 then scratch(ctx, "_cover")[bot:key()] = nil; return 0 end
		local danger_fn = function(p) return ALB.danger.at(p) end
		local best = ALB.survival.retreat_point(points, danger_fn, bpos, {
			max_dist = ALB.C.behavior_cover_range or 3000,
		})
		scratch(ctx, "_cover")[bot:key()] = best
		if not best then return 0 end
		local there = danger_fn(best)
		if not ALB.survival.is_safer(here, there) then return 0 end
		return math.min(45, 20 + (here - there) * 5)
	end,
	act = function(bot, ctx)
		local pos = scratch(ctx, "_cover")[bot:key()]
		if not pos then return false end
		return ALB.behavior:_reposition(bot, spread_for(bot, ctx, pos), SURVIVAL_MOVE)
	end,
})

-- regroup: under elevated danger, an isolated idle bot moves toward the crew's
-- centre of mass -- safety in numbers -- instead of lingering alone.
BH:register_behavior({
	id = "regroup",
	setting = "behavior_regroup",
	capability = "regroup",
	can_run = function(_bot, _ctx) return elevated() end,
	utility = function(bot, ctx)
		if not ALB.survival then return 0 end
		local c = ALB.survival.crew_centre(crew_positions(ctx, bot))
		if not c then scratch(ctx, "_regroup")[bot:key()] = nil; return 0 end
		local isolated = ALB.C.behavior_regroup_isolated or 2500
		local d = ALB.survival.isolation(bot:position(), c)
		if not ALB.survival.is_isolated(bot:position(), c, isolated) then
			scratch(ctx, "_regroup")[bot:key()] = nil
			return 0
		end
		scratch(ctx, "_regroup")[bot:key()] = c
		local range = ALB.C.behavior_regroup_range or 8000
		return 25 * math.min((d - isolated) / range, 1)
	end,
	act = function(bot, ctx)
		local pos = scratch(ctx, "_regroup")[bot:key()]
		if not pos then return false end
		-- The centre is one point by definition, so without a spread the whole crew
		-- converges on the same spot -- and then scatters as the centre moves with
		-- them. That is the cluster-and-separate loop.
		return ALB.behavior:_reposition(bot, spread_for(bot, ctx, pos), SURVIVAL_MOVE)
	end,
})
