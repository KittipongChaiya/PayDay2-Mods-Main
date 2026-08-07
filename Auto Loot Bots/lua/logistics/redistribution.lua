-- Auto Loot Bots :: redistribution planner (v3 cooperative logistics)
--
-- When the environment changes mid-delivery -- an escape opens or moves, a bag is
-- secured, the drop-off set changes -- an in-flight carrier may now have a much
-- better drop-off available than the one it is walking to. This pure helper
-- decides whether the improvement is worth switching for (a margin guards against
-- thrashing between near-equal options). The delivery manager applies the switch.

local ALB = _G.AutoLootBots

ALB.redistribution = ALB.redistribution or {}
local R = ALB.redistribution

-- Switch to the alternative only if it is meaningfully shorter than the current
-- route (best_len < current_len * margin, margin < 1).
function R.should_switch(current_len, best_len, margin)
	if not current_len or not best_len then return false end
	if current_len == math.huge then return best_len < math.huge end
	return best_len < current_len * (margin or 0.8)
end
