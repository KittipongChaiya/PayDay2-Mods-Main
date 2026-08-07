-- Auto Loot Bots :: logistics support behaviours (optional, off by default)
--
-- What remains here after v5.7 split the old "tactical" set along the line that
-- actually matters. `assist_combat` and `escort_player` were combat decisions and
-- moved to providers/deprecated.lua, where a combat-AI mod can take them over.
-- `clear_path` stayed, because it is not a combat behaviour at all: it unblocks a
-- ROUTE. A wedged teammate is a logistics problem, and the mod that owns logistics
-- should be the one to deal with it.
--
-- It only ever issues the gentle repositioning objective from behaviour.lua (which
-- yields to threats and respects the vanilla availability gate), acts only on
-- genuinely idle bots, and is outranked by looting (100) and reviving (90).
--
-- The behaviour memoises its chosen target on the per-tick ctx (keyed by bot) so
-- act() repositions toward exactly what utility() scored.

local ALB = _G.AutoLootBots
local BH = ALB.behavior

local function scratch(ctx, name)
	ctx[name] = ctx[name] or {}
	return ctx[name]
end

-- Clear path: move toward a teammate the navigation manager recently had to
-- unstick, to help unblock the route.
BH:register_behavior({
	id = "clear_path",
	setting = "behavior_clear_path",
	can_run = function(_bot, ctx) return #ctx.stuck_positions > 0 end,
	utility = function(bot, ctx)
		local best_d, target = math.huge, nil
		local bpos = bot:position()
		for _, pos in ipairs(ctx.stuck_positions) do
			local d = mvector3.distance(bpos, pos)
			if d < best_d then best_d = d; target = pos end
		end
		scratch(ctx, "_clear")[bot:key()] = target
		if not target then return 0 end
		return 35 * (1 - math.min(best_d / 4000, 1))
	end,
	act = function(bot, ctx)
		local pos = scratch(ctx, "_clear")[bot:key()]
		if not pos then return false end
		return ALB.behavior:_reposition(bot, pos)
	end,
})
