-- Enhanced Police AI :: plan composition
--
-- Turns the analysis into directives the writer can apply, and nothing else. The
-- plan is the last pure step: after this, everything is a bounded write against
-- live state.
--
-- The contract that keeps the mod honest is here, in one rule:
--
--     the plan may ask for a tactic to be REMOVED from a squad, never added.
--
-- Removing one chooses between options vanilla already gave that unit at spawn.
-- Adding one would be inventing behaviour the game never assigned it.
--
-- The levers, all of them, and the vanilla branch each one drives:
--
--   in_place_t     -- back-dated past vanilla's own `> 15` push threshold at
--                     groupaistatebesiege.lua:3116, so a squad the coordinator has
--                     decided is ready moves this cycle instead of next minute.
--                     Only ever moved backwards.
--   deny "charge"  -- :3073. Keeps an anchoring squad on its ground instead of
--                     converting to a rush the moment its dwell is long enough.
--
-- That is the complete list, and it is deliberately much shorter than it was.
-- Three levers were removed after they were traced back to the source:
--
--   * denying "ranged_fire" was the old way to force a push. It works, but :3116
--     sets `push` -- and :3171 gates vanilla's entire flanking search on `not
--     push`. Every squad the mod pushed this way was a squad that could no longer
--     flank. The in_place_t lever reaches the same branch without that cost.
--   * denying "flank" on the fixing element was a no-op: a squad already in
--     contact takes the open_fire branch at :3114 and never reaches the flank
--     search at all.
--   * rewriting task_data.target_areas[1] repointed the assault, but :666 feeds
--     the same field to _find_spawn_group_near_area, so it moved where
--     reinforcements spawn. Out of scope for a mod that changes movement only.
--
-- Flanking is therefore not a job the mod hands out. Vanilla flanks when a
-- flank-capable squad approaching the crew finds another assault squad already on
-- the direct route (:3171-3205); the fix/assault split makes that arrangement more
-- common, but the mod does not claim to cause it. What the mod does guarantee is
-- that it never destroys a flank that vanilla was going to make.
--
-- Pure: reads a snapshot, returns a new table.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util
-- Siblings are resolved at call time, never captured at load time; see the
-- note in tactics/coordination.lua for the fault that rule exists to prevent.
local function CO() return EPA.coordination end
local function PACING() return EPA.pacing end
local function SUPP() return EPA.suppression end
local function ROLES() return EPA.roles end

local PL = {}
EPA.plan = PL

-- Jobs that mean the squad is closing on the crew this cycle. Evaluated on call,
-- not built at load time -- a table literal keyed off a sibling module is the same
-- load-order fault in a different shape.
local function is_moving(job)
	local JOB = CO().JOB
	return job == JOB.ASSAULT or job == JOB.BREACH
end

-- Only ever a subset of what the squad already has: deny() drops any name the
-- squad was not carrying, so a directive can never reference a tactic that is not
-- there to remove.
local function deny(directive, tactics_map, ...)
	for i = 1, select("#", ...) do
		local name = (select(i, ...))
		if tactics_map[name] then
			directive.deny_tactics = directive.deny_tactics or {}
			directive.deny_tactics[#directive.deny_tactics + 1] = name
		end
	end
end

function PL.build(snap, session, config)
	local plan = {
		t = U.num(snap and snap.t, 0),
		phase = snap and snap.phase,
		cycle = session and session.cycle or 0,
		groups = {},
		group_order = {},
		suppression = { open = false },
		truncated = snap and snap.truncated or nil,
	}
	if type(snap) ~= "table" or type(snap.groups) ~= "table" then return plan end

	local jobs, meta = CO().allocate(snap, session, config)
	meta = meta or {}
	plan.focus_area_id = meta.target_area_id
	plan.stalled = meta.stalled

	local movers = {}

	for _, id in ipairs(snap.group_order or {}) do
		local group = snap.groups[id]
		local allocation = jobs[id]
		if group and allocation then
			local caps = ROLES().classify(group)
			local tactics_map = group.tactics_map or {}
			local job = allocation.job

			local directive = {
				job = job,
				reason = allocation.reason,
				target_area_id = allocation.target_area_id,
			}

			if job == CO().JOB.WITHDRAW then
				directive.withdraw = true

			elseif job == CO().JOB.HOLD then
				-- A shield squad that converts to a charge stops being an anchor
				-- and strands itself in the open.
				deny(directive, tactics_map, "charge")

			elseif is_moving(job) then
				local commit = PACING().may_commit(group, snap, config, session)
				if config.get("pacing") == false then
					-- Without pacing the mod does not touch timing at all; vanilla's
					-- own dwell test decides when the squad moves.
					commit = false
				end

				if commit then
					-- nil when the squad already satisfies vanilla's threshold on
					-- its own, which is the common case late in an assault.
					directive.in_place_t =
						PACING().commit_in_place_t(plan.t, group.in_place_t, config, session)
				end
				directive.commit = commit or nil

				movers[#movers + 1] = {
					id = id,
					can_suppress = caps.can_suppress,
					committing = commit and true or false,
				}
			end

			plan.groups[id] = directive
			plan.group_order[#plan.group_order + 1] = id
		end
	end

	plan.suppression = SUPP().decide(snap, movers, session, config)
	plan.movers = movers

	return plan
end

-- One line for the debug log: what the force was told to do this cycle.
function PL.summary(plan)
	if type(plan) ~= "table" then return "" end

	local counts, order = {}, {}
	for _, id in ipairs(plan.group_order or {}) do
		local job = plan.groups[id].job
		if not counts[job] then order[#order + 1] = job end
		counts[job] = (counts[job] or 0) + 1
	end
	table.sort(order)

	local parts = {}
	for i = 1, #order do
		parts[#parts + 1] = string.format("%s=%d", order[i], counts[order[i]])
	end

	return string.format("cycle %d: %s | focus area %s%s%s",
		U.num(plan.cycle, 0),
		#parts > 0 and table.concat(parts, " ") or "idle",
		tostring(plan.focus_area_id),
		plan.suppression and plan.suppression.open and " | grenades" or "",
		plan.stalled and " | stalled" or "")
end

return PL
