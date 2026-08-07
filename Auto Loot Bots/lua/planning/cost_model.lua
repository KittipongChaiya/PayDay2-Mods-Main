-- Auto Loot Bots :: cost model (v3 planning)
--
-- Turns a candidate (bot, bag) pairing into a single COST for the assignment
-- solver (which minimises), generalising v2's scoring (scheduler.lua's
-- ALB.scoring). It reuses the proven v2 score -- value, efficiency, distance,
-- mission progression, escape availability, danger -- so tuning stays consistent,
-- and layers the v3 congestion term on top: piling multiple bots onto the same
-- drop-off area is discouraged so deliveries spread out.
--
-- Cost = -(score). Higher score (better pairing) => lower cost => preferred.

local ALB = _G.AutoLootBots

ALB.cost_model = ALB.cost_model or {}
local CM = ALB.cost_model

-- `total_route` is the bot->bag->drop-off length; `safe` whether it avoids unsafe
-- areas; `ctx` the planning context ({ loud = ... }); `congestion` how many other
-- bots already target this bag's drop-off area.
function CM.pair_cost(bag, total_route, safe, ctx, congestion)
	local score = ALB.scoring.score(bag, total_route, safe, ctx)
	local w_cong = ALB.settings.w_congestion or 0
	score = score - w_cong * (congestion or 0)
	return -score
end
