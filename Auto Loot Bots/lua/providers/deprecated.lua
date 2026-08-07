-- Auto Loot Bots :: deprecated combat behaviours (v5.7)
--
-- `assist_combat` and `escort_player` are combat decisions. Moving toward an ally
-- who is under fire, or shadowing a player because the ground around them is
-- unsafe, is offensive positioning driven by a threat picture -- which is exactly
-- the category v5.7 stops making decisions in.
--
-- They are here rather than deleted because they shipped, they have their own
-- options-menu entries, and a player who switched one on and liked it should not
-- have it disappear in an update. So they keep working, unchanged, under three
-- conditions that make them impossible to confuse with the mod's real behaviour:
--
--   1. They are owned by the BUILT-IN provider, through the capabilities `assist`
--      and `escort`. A combat-AI mod that claims either one makes the matching
--      behaviour unreachable -- not merely outranked, but withdrawn from the
--      utility contest entirely, so there is no possibility of the two mods
--      steering the same idle bot.
--   2. They sit behind `legacy_combat_assist` as well as their own settings, which
--      gives a single switch that turns the whole deprecated category off.
--   3. Nothing new is ever added here. This file only shrinks.
--
-- REMOVAL CONDITION, written down rather than left to judgement: they go once a
-- combat-AI mod exists that registers `assist` and `escort`, and
-- docs/MIGRATION-v5.7.md has shipped in a tagged release naming it as the
-- replacement. Until a player has somewhere to go, taking this away is just
-- breaking their game.
--
-- Both only ever issue the gentle repositioning objective from behaviour.lua, only
-- act on genuinely idle bots, and are outranked by looting and reviving -- exactly
-- as they were in v5.6.

local ALB = _G.AutoLootBots
local BH = ALB.behavior

local function scratch(ctx, name)
	ctx[name] = ctx[name] or {}
	return ctx[name]
end

-- The deprecated category as a whole. Defaults ON so that upgrading changes
-- nothing for a player who had one of these switched on; it is the switch that
-- will flip to off in a later version, ahead of removal.
local function category_enabled()
	if not ALB.settings then return false end
	return ALB.settings.legacy_combat_assist and true or false
end

-- assist_combat: move toward an ally standing in an unsafe (enemy-held) area to
-- add guns nearby. Loud only.
BH:register_behavior({
	id = "assist_combat",
	setting = "behavior_assist_combat",
	capability = "assist",
	deprecated = true,
	enabled = category_enabled,
	can_run = function(_bot, ctx) return ctx.loud end,
	utility = function(bot, ctx)
		local range = ALB.C.behavior_assist_range or 3000
		local best_d, target = range + 1, nil
		local bpos = bot:position()
		for _, ally in ipairs(ctx.allies) do
			if ALB.util.is_alive(ally) and ally ~= bot then
				local seg = ALB.nav.seg_of_unit(ally)
				if seg and not ALB.nav.seg_safe(seg) then
					local d = mvector3.distance(bpos, ally:position())
					if d <= range and d < best_d then best_d = d; target = ally end
				end
			end
		end
		scratch(ctx, "_assist")[bot:key()] = target
		if not target then return 0 end
		return 40 * (1 - best_d / range)
	end,
	act = function(bot, ctx)
		local target = scratch(ctx, "_assist")[bot:key()]
		if not ALB.util.is_alive(target) then return false end
		return ALB.behavior:_reposition(bot, target:position())
	end,
})

-- escort_player: stay near the human player most in need (unsafe area, or simply
-- the nearest within range), guarding them.
BH:register_behavior({
	id = "escort_player",
	setting = "behavior_escort",
	capability = "escort",
	deprecated = true,
	enabled = category_enabled,
	can_run = function(_bot, ctx) return #ctx.players > 0 end,
	utility = function(bot, ctx)
		local range = ALB.C.behavior_escort_range or 2500
		local best_need, target = 0, nil
		local bpos = bot:position()
		for _, p in ipairs(ctx.players) do
			if ALB.util.is_alive(p) then
				local d = mvector3.distance(bpos, p:position())
				if d <= range then
					local seg = ALB.nav.seg_of_unit(p)
					local unsafe = seg and not ALB.nav.seg_safe(seg)
					local need = (unsafe and 30 or 15) * (1 - d / range)
					if need > best_need then best_need = need; target = p end
				end
			end
		end
		scratch(ctx, "_escort")[bot:key()] = target
		return target and best_need or 0
	end,
	act = function(bot, ctx)
		local target = scratch(ctx, "_escort")[bot:key()]
		if not ALB.util.is_alive(target) then return false end
		return ALB.behavior:_reposition(bot, target:position())
	end,
})
