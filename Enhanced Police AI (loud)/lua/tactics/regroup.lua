-- Enhanced Police AI :: tactical withdrawal
--
-- A squad reduced to a survivor or two contributes nothing by walking into the
-- same doorway again. Withdrawing it is better tactics and, incidentally, better
-- for the assault: vanilla's retire path frees the slot for a coherent squad.
--
-- Withdrawal is executed through vanilla's own _assign_group_to_retire, so this
-- module only decides *whether*. Two guard rails apply, and neither is a
-- difficulty throttle:
--
--   * the last squads standing never leave, because an assault that evaporates is
--     not a tactical withdrawal, it is a bug the player experiences as the police
--     giving up;
--   * a squad already retiring is left alone.
--
-- Pure: no engine access.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local RG = {}
EPA.regroup = RG

-- Squads that must remain committed before any squad is allowed to withdraw.
RG.MIN_ENGAGED_SQUADS = 3

function RG.should_withdraw(group, session, config, engaged_count)
	if type(group) ~= "table" then return false end
	if config.get("regroup") == false then return false end

	-- Never asked twice, and never of a squad vanilla has already retired.
	if U.get(group, "objective", "type") == "retire" then return false end

	if U.num(engaged_count, 0) < RG.MIN_ENGAGED_SQUADS then return false end

	local threshold = U.num(config.get("retire_strength_ratio"), 0.34)
	return session.strength_ratio(group.id) < threshold
end

-- How many squads in a snapshot are still committed to the assault. The caller
-- passes this to should_withdraw so the whole force is judged once per cycle
-- rather than once per squad.
function RG.engaged_count(snap)
	if type(snap) ~= "table" then return 0 end
	local n = 0
	for _, id in ipairs(snap.group_order or {}) do
		local group = snap.groups[id]
		if group and U.get(group, "objective", "type") ~= "retire" then
			n = n + 1
		end
	end
	return n
end

return RG
