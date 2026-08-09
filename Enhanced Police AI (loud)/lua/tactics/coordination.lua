-- Enhanced Police AI :: squad coordination
--
-- Vanilla decides one squad at a time and never compares them, so squads
-- routinely do the same thing at the same time or nothing at all: three rifle
-- squads all holding while a lone shotgun squad walks into the crew, or a flanking
-- element arriving after the frontal push has already been beaten off.
--
-- This module looks at the whole force once per AI cycle and gives every squad a
-- job that complements the others:
--
--   FIX      hold the crew in contact so they cannot reposition freely;
--   ASSAULT  close on the crew while they are fixed;
--   BREACH   force an entry that has stalled;
--   HOLD     anchor ground (shields, which manoeuvre badly and absorb well);
--   WITHDRAW leave, having been shot to pieces;
--   NONE     nothing to coordinate -- vanilla decides alone.
--
-- The one hard rule is that a mover is always supported: nobody is sent forward
-- until somebody is holding the crew in contact. There is deliberately no cap on
-- how many squads may move -- if a force has four assault squads, all four press.
-- Coordination shapes direction and support, never willingness.
--
-- Pure: reads a snapshot, returns a new table. No engine access, no randomness,
-- and it walks the snapshot's sorted order so the allocation is reproducible.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

-- Sibling modules are resolved when they are called, never captured at load time.
-- Capturing one means this module's correctness silently depends on its position
-- in init.lua's list -- a dependency nothing checks and no unit test can see,
-- because every test file loads modules in its own order. That fault shipped once
-- (coordination captured `regroup`, which init.lua loads three entries later, so
-- the reference was nil in the real game and only in the real game). These
-- accessors cost one table index and remove the entire class of fault.
local function ROLES() return EPA.roles end
local function THREAT() return EPA.threat end
local function REGROUP() return EPA.regroup end

local CO = {}
EPA.coordination = CO

CO.JOB = {
	FIX = "fix",
	ASSAULT = "assault",
	BREACH = "breach",
	HOLD = "hold",
	WITHDRAW = "withdraw",
	NONE = "none",
}

CO.JOB_NAMES = {}
for _, name in pairs(CO.JOB) do CO.JOB_NAMES[name] = true end

-- How long the fixing element must have been static, with the crew still holding
-- the objective, before the attack counts as stalled and a breacher is committed.
CO.STALL_SECONDS = 25

-- Preference when choosing which squad fixes. Higher wins; ties break on group id.
local function fix_score(group, caps)
	local score = 0
	if caps.can_coverfire then score = score + 4 end
	if caps.can_ranged then score = score + 3 end
	if caps.role == ROLES().ROLE.BASE_OF_FIRE then score = score + 3 end
	-- A squad already in contact is the cheapest one to leave in contact.
	if U.get(group, "objective", "open_fire") then score = score + 2 end
	-- Bigger squads make a better base of fire.
	score = score + math.min(U.num(group.unit_count, 0), 6) * 0.1
	return score
end

-- Preference when choosing the primary assault element.
local function assault_score(group, caps)
	local score = 0
	if caps.role == ROLES().ROLE.ASSAULT then score = score + 4 end
	if caps.role == ROLES().ROLE.BREACHER then score = score + 3 end
	if caps.can_charge then score = score + 2 end
	if group.is_chasing then score = score + 1 end
	score = score + math.min(U.num(group.unit_count, 0), 6) * 0.1
	return score
end

local function breach_score(group, caps)
	local score = 0
	if caps.role == ROLES().ROLE.BREACHER then score = score + 5 end
	if caps.can_charge then score = score + 3 end
	if caps.can_suppress then score = score + 1 end
	score = score + math.min(U.num(group.unit_count, 0), 6) * 0.1
	return score
end

-- Deterministic argmax over the candidate ids: highest score, lowest id on a tie.
local function pick(ids, groups, caps_by_id, score_fn, filter)
	local best_id, best_score
	for i = 1, #ids do
		local id = ids[i]
		local group, caps = groups[id], caps_by_id[id]
		if not filter or filter(group, caps) then
			local score = score_fn(group, caps)
			if not best_score or score > best_score then
				best_id, best_score = id, score
			end
		end
	end
	return best_id
end

-- Where the force should be pressing: the area holding the crew member most worth
-- attacking, falling back to the director's own target area.
--
-- This is used only to decide which squad fixes and which closes. It is never
-- written back to the game: the field that would express it, task_data
-- target_areas[1], also drives _find_spawn_group_near_area (:666), so writing it
-- would move where reinforcements spawn.
local function choose_focus_area(snap)
	local key = THREAT().primary_target(snap)
	local crew = key and snap.criminals[key]
	if crew and crew.area_id then
		return crew.area_id, key
	end
	return snap.target_area_id, nil
end

function CO.allocate(snap, session, config)
	local jobs = {}
	if type(snap) ~= "table" then return jobs end

	local order = snap.group_order or {}
	local groups = snap.groups or {}

	local function assign(id, job, reason, target_area_id)
		jobs[id] = { job = job, reason = reason, target_area_id = target_area_id }
	end

	-- Nothing to coordinate against, or coordination switched off: every squad is
	-- left exactly as vanilla would have it.
	if config.get("coordination") == false or U.num(snap.active_criminal_count, 0) == 0 then
		for i = 1, #order do assign(order[i], CO.JOB.NONE, "nothing to coordinate") end
		return jobs
	end

	local target_area_id, target_crew = choose_focus_area(snap)
	if not target_area_id then
		for i = 1, #order do assign(order[i], CO.JOB.NONE, "no target area") end
		return jobs
	end

	local caps_by_id = ROLES().classify_all(snap)
	local engaged = REGROUP().engaged_count(snap)

	-- Pass 1 -- squads that are leaving, and squads that anchor rather than move.
	local candidates = {}
	for i = 1, #order do
		local id = order[i]
		local group, caps = groups[id], caps_by_id[id]
		if REGROUP().should_withdraw(group, session, config, engaged) then
			assign(id, CO.JOB.WITHDRAW, "spent")
		elseif caps.can_hold and caps.role == ROLES().ROLE.ANCHOR then
			-- Shields hold ground. Sending one on a flanking route wastes the one
			-- thing it is good at and strands it in the open.
			assign(id, CO.JOB.HOLD, "anchor", group.area_id)
		else
			candidates[#candidates + 1] = id
		end
	end

	if #candidates == 0 then return jobs end

	-- Pass 2 -- the fixing element. Somebody always holds the crew in contact
	-- before anybody moves; this is the rule that makes every other job coherent.
	local fixer_id = pick(candidates, groups, caps_by_id, fix_score)
	assign(fixer_id, CO.JOB.FIX, "holds contact", target_area_id)

	local remaining = {}
	for i = 1, #candidates do
		if candidates[i] ~= fixer_id then remaining[#remaining + 1] = candidates[i] end
	end
	if #remaining == 0 then return jobs end

	-- Has the attack stalled? The fixing element has been static a long time, the
	-- crew still hold the objective, and nobody has managed to get into it.
	local stalled = false
	if config.get("breaching") ~= false then
		local fixer = groups[fixer_id]
		local in_place_t = U.num(fixer.in_place_t, nil)
		local target_area = snap.areas and snap.areas[target_area_id]
		local somebody_inside = false
		for i = 1, #candidates do
			if groups[candidates[i]].area_id == target_area_id then somebody_inside = true break end
		end
		stalled = in_place_t ~= nil
			and U.num(snap.t, 0) - in_place_t > CO.STALL_SECONDS
			and target_area ~= nil and target_area.has_criminals == true
			and not somebody_inside
	end

	-- Pass 3 -- the entry. A stalled attack gets a breacher; otherwise the best
	-- assault element leads.
	local lead_id, lead_job, lead_reason
	if stalled then
		lead_id = pick(remaining, groups, caps_by_id, breach_score,
			function(_, caps) return caps.can_charge end)
		lead_job, lead_reason = CO.JOB.BREACH, "forces the stalled entry"
	end
	if not lead_id then
		lead_id = pick(remaining, groups, caps_by_id, assault_score,
			function(_, caps) return caps.can_charge end)
		lead_job, lead_reason = CO.JOB.ASSAULT, "leads the entry"
	end

	if lead_id then
		assign(lead_id, lead_job, lead_reason, target_area_id)
	end

	-- Pass 4 -- everybody else. A squad that can close, closes: there is no cap on
	-- how many squads press an attack. A squad that cannot joins the base of fire,
	-- which is worth more than leaving it to wander.
	--
	-- Flanking is deliberately not a job here. Vanilla's flank search (:3171) runs
	-- only for a squad taking the approach branch, and is gated on `not push` --
	-- so any squad the mod commits to a push has, by construction, given up its
	-- flank. The fix/assault split makes vanilla's own precondition (another
	-- assault squad already on the direct route) more common; that is the whole of
	-- the mod's contribution to flanking, and it is an arrangement, not an order.
	for i = 1, #remaining do
		local id = remaining[i]
		if not jobs[id] then
			local group, caps = groups[id], caps_by_id[id]
			if caps.can_charge then
				assign(id, CO.JOB.ASSAULT, "presses the attack", target_area_id)
			elseif caps.can_ranged or caps.can_coverfire then
				assign(id, CO.JOB.FIX, "adds to the base of fire", target_area_id)
			else
				assign(id, CO.JOB.NONE, "no applicable job")
			end
		end
	end

	-- Metadata is returned separately rather than mixed into the job map: callers
	-- iterate that map, and a non-job entry in it would be read as a squad.
	return jobs, {
		target_crew_key = target_crew,
		target_area_id = target_area_id,
		fixer_id = fixer_id,
		lead_id = lead_id,
		stalled = stalled or nil,
	}
end

return CO
