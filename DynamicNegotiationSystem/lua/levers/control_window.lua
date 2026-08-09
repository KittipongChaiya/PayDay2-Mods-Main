-- Dynamic Negotiation System :: L2 -- a longer negotiation window between assaults
--
-- _end_regroup_task is where vanilla schedules the next assault:
--     assault.next_dispatch_t = t + _get_difficulty_dependent_value(assault.delay)
-- This lever adds to that number, and only that number. It is purely additive on
-- top of whatever vanilla (or another mod hooking the same method) decided, so the
-- difficulty curve and any external adjustment are preserved.
--
-- Two cases are deliberately left alone:
--   * next_dispatch_t is nil -- an assault is running, or a mission script has
--     taken over the schedule. Writing here would either crash or schedule an
--     assault the script did not ask for.
--   * assault.disabled -- the mission script owns the assault cycle entirely.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local CW = {}
DNS.lever_control_window = CW

-- Push the next assault out by `bonus_s`. Returns the seconds actually added, so
-- the caller can charge them against the per-heist budget.
function CW.apply(task_data, bonus_s)
	local bonus = U.num(bonus_s, 0)
	if bonus <= 0 then return 0 end

	if type(task_data) ~= "table" then return 0 end
	local assault = task_data.assault
	if type(assault) ~= "table" then return 0 end
	if assault.disabled then return 0 end

	local scheduled = U.num(assault.next_dispatch_t, nil)
	if scheduled == nil then return 0 end

	assault.next_dispatch_t = scheduled + bonus
	DNS.log:debug("control window +%.1fs (next assault at %.1f)", bonus, assault.next_dispatch_t)
	return bonus
end
