-- Dynamic Negotiation System :: L3 -- fewer attackers committed to the assault
--
-- `assault_task.force` is vanilla's own budget for how many enemies are committed
-- to an assault at once. It is set in _begin_assault_task and consumed on later
-- ticks, so reducing it immediately afterwards is both safe and exactly the knob a
-- commander with hostages to lose would turn down. Nothing else is touched: the
-- force POOL, the spawn groups, the spawn points and the unit tables are all
-- vanilla, so this changes intensity, never composition.
--
-- The floor is absolute and not configurable: a negotiation should soften an
-- assault, never reduce it to a token gesture.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local F = {}
DNS.lever_force = F

F.MIN_FORCE = 4

-- Scale the committed force. Returns true only if the value actually changed.
function F.apply(assault_task, force_mul)
	if type(assault_task) ~= "table" then return false end

	local mul = U.num(force_mul, 0)
	if mul <= 0 or mul >= 1 then return false end

	local force = U.num(assault_task.force, nil)
	if force == nil then return false end

	-- A force already at or below the floor is left exactly as vanilla set it --
	-- the floor is a lower bound on softening, not a value to snap up to.
	if force <= F.MIN_FORCE then return false end

	local softened = math.ceil(force * mul)
	if softened < F.MIN_FORCE then softened = F.MIN_FORCE end
	if softened >= force then return false end

	assault_task.force = softened
	DNS.log:debug("assault force %d -> %d", force, softened)
	return true
end
