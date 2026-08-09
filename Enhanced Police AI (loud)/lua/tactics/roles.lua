-- Enhanced Police AI :: squad roles and capabilities
--
-- Vanilla already tells every squad what it is good at: the tactics list its
-- leader carries, assigned at spawn from the group's tweak entry
-- (groupaitweakdata.lua:1342). This module reads that list and says two things
-- about the squad --
--
--   role         : the one job it is best at, used to allocate the fight;
--   capabilities : everything it is *able* to do, used to check an allocation.
--
-- Keeping those separate is what stops a shield wall from being told to flank. The
-- coordinator picks jobs from capabilities and prefers squads whose role matches.
--
-- Pure: it reads a snapshot table and returns a new table. No engine access.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local R = {}
EPA.roles = R

R.ROLE = {
	ANCHOR = "anchor",             -- shields: holds ground and absorbs fire
	BASE_OF_FIRE = "base_of_fire", -- rifles: fixes the crew in place
	ASSAULT = "assault",           -- shotguns: closes and clears
	FLANKER = "flanker",           -- tazers and flanking shotguns: takes the second axis
	BREACHER = "breacher",         -- heavies: forces an entry nothing else can
	SUPPORT = "support",           -- anything unrecognised: never given a lead job
}

R.ROLE_NAMES = {}
for _, name in pairs(R.ROLE) do R.ROLE_NAMES[name] = true end

-- Classification is first-match, most specialised first. A squad that can do
-- several things is named by the one that is hardest to substitute: there is
-- always another rifle squad, but only one unit on the map can breach.
local function role_of(map)
	if map.shield then return R.ROLE.ANCHOR end
	if map.charge and map.murder and not map.flank then return R.ROLE.BREACHER end
	if map.flank and map.charge then return R.ROLE.FLANKER end
	if map.charge then return R.ROLE.ASSAULT end
	if map.ranged_fire then return R.ROLE.BASE_OF_FIRE end
	if map.flank then return R.ROLE.FLANKER end
	return R.ROLE.SUPPORT
end

-- What the squad is able to do, regardless of what it is best at. Every entry
-- corresponds to a vanilla tactic the decision branches actually read, so a
-- capability can never promise behaviour the game cannot produce.
function R.classify(group)
	local map = group and group.tactics_map
	if type(map) ~= "table" then
		-- No tactics means vanilla itself would fall through most of its tactical
		-- branches for this squad. Claiming a capability here would be inventing
		-- behaviour, so the safe classification is support with nothing enabled.
		return {
			role = R.ROLE.SUPPORT,
			can_flank = false,
			can_charge = false,
			can_suppress = false,
			can_coverfire = false,
			can_deathguard = false,
			can_hold = false,
			can_ranged = false,
		}
	end

	return {
		role = role_of(map),
		can_flank = map.flank == true,
		can_charge = map.charge == true,
		can_suppress = map.smoke_grenade == true or map.flash_grenade == true,
		can_coverfire = map.provide_coverfire == true,
		can_deathguard = map.deathguard == true,
		can_hold = map.shield == true or map.shield_cover == true,
		can_ranged = map.ranged_fire == true,
	}
end

-- Classify every squad in a snapshot, keyed by group id. Walked in the snapshot's
-- own sorted order so the result is built identically every time.
function R.classify_all(snap)
	local out = {}
	if type(snap) ~= "table" then return out end
	for _, id in ipairs(snap.group_order or {}) do
		out[id] = R.classify(snap.groups[id])
	end
	return out
end

return R
