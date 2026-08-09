-- Enhanced Police AI :: per-unit tactics, clone on write
--
-- A unit's tactics list is not the unit's own. Vanilla hands out the same array
-- object from tweak_data.group_ai._tactics to every squad of that type
-- (groupaitweakdata.lua:1457 and on), so editing it in place would retune every
-- SWAT squad in the game for the rest of the session -- including squads this mod
-- never looked at, and including the tweak data a *different* mod is reading.
--
-- So the first edit to a unit replaces its shared array and map with private
-- copies, and the originals are remembered so they can be put back exactly. This
-- is what invariant I7 and I8 rest on.
--
-- Only removals are ever made here; see tactics/plan.lua for why the mod never
-- adds a tactic a unit was not given.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local TM = {}
EPA.tactics_map = TM

-- Units whose tactics the mod has replaced, with their originals. Keyed by the
-- u_data table itself, so a unit that is destroyed simply stops being reachable.
local function registry(session)
	session._tactics_registry = session._tactics_registry or {}
	return session._tactics_registry
end

local function make_private(u_data, session)
	local reg = registry(session)
	if reg[u_data] then return true end

	local original = u_data.tactics
	if type(original) ~= "table" then return false end

	reg[u_data] = {
		tactics = original,
		tactics_map = u_data.tactics_map,
	}

	u_data.tactics = U.copy_array(original)
	u_data.tactics_map = U.set_from_array(u_data.tactics)
	return true
end

-- Remove each named tactic from this unit, cloning first. Names the unit does not
-- carry are ignored, so a directive can never leave a unit in a state vanilla
-- would not recognise.
function TM.deny(u_data, names, session)
	if type(u_data) ~= "table" or type(names) ~= "table" or #names == 0 then return 0 end
	if type(u_data.tactics) ~= "table" then return 0 end

	-- Only clone if there is actually something to remove.
	local present = false
	for i = 1, #names do
		if U.index_of(u_data.tactics, names[i]) then present = true break end
	end
	if not present then return 0 end

	if not make_private(u_data, session) then return 0 end

	local removed = 0
	for i = 1, #names do
		local idx = U.index_of(u_data.tactics, names[i])
		if idx then
			table.remove(u_data.tactics, idx)
			removed = removed + 1
		end
	end

	u_data.tactics_map = U.set_from_array(u_data.tactics)
	return removed
end

-- Put every edited unit back exactly as vanilla had it. Called when the mod goes
-- dormant and at the end of a heist, so nothing the mod did outlives the assault
-- it did it for.
function TM.restore_all(session)
	local reg = session and session._tactics_registry
	if type(reg) ~= "table" then return 0 end

	local restored = 0
	for u_data, original in pairs(reg) do
		if type(u_data) == "table" then
			u_data.tactics = original.tactics
			u_data.tactics_map = original.tactics_map
			restored = restored + 1
		end
	end

	session._tactics_registry = {}
	return restored
end

function TM.edited_count(session)
	return U.count(session and session._tactics_registry)
end

return TM
