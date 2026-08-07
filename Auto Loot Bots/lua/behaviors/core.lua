-- Auto Loot Bots :: core behaviours (passive arbitration)
--
-- These represent the roles the existing v2 systems already own -- looting
-- (scheduler + jobs) and reviving (priorities + vanilla) -- plus the idle
-- fallback (wait). They are "passive": when one wins, the behaviour manager
-- simply does NOT claim the bot, letting the authoritative system act. Their only
-- job in the utility contest is to outrank the tactical behaviours, so a bot that
-- could loot or revive is never pulled into assisting/escorting instead.

local ALB = _G.AutoLootBots
local BH = ALB.behavior

-- Looting always wins when there is loot work to be done.
BH:register_behavior({
	id = "carry_loot",
	passive = true,
	utility = function(_bot, ctx)
		return ctx.has_loot_work and 100 or 0
	end,
})

-- Reviving a nearby downed ally outranks all tactical behaviours (but not loot,
-- matching v2 where a carrying bot finishes its delivery first -- carriers are
-- never in the idle set this manager sees).
BH:register_behavior({
	id = "revive",
	passive = true,
	utility = function(bot, ctx)
		if not ALB.settings.revive_priority then return 0 end
		local range = ALB.settings.revive_range or 2500
		for _, downed in ipairs(ctx.downed) do
			if ALB.util.is_alive(downed) and downed ~= bot then
				if mvector3.distance(bot:position(), downed:position()) <= range then
					return 90
				end
			end
		end
		return 0
	end,
})

-- The always-available floor: hold/idle. Passive, so "waiting" is exactly vanilla
-- follow behaviour -- we set no objective and let the game handle the idle bot.
BH:register_behavior({
	id = "wait",
	passive = true,
	utility = function() return 1 end,
})
