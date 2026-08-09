-- Enhanced Police AI :: the engine boundary (write side)
--
-- The only module in the mod that writes to the live game. Everything it may write
-- is on one whitelist, every value is checked against its field's domain before it
-- goes anywhere, and every write is either a field vanilla recomputes itself each
-- cycle or one this module can put back (runtime/tactics_map).
--
-- It resolves the plan's ids back against live state rather than holding
-- references: a squad or unit that died between analysis and application is a
-- lookup miss and is skipped, not a dangling reference chased into a crash.
--
-- Nothing here decides anything. If you are looking for why a squad was told to do
-- something, it is in tactics/.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util
-- Resolved at call time; see the note in tactics/coordination.lua.
local function TM() return EPA.tactics_map end

local SH = {}
EPA.shaping = SH

-- Every field the mod may ever write, and nothing else. A write attempted against
-- a field absent from this table is a bug, and the test that iterates it is what
-- catches one being added without thought.
SH.WRITABLE = {
	-- On a squad: when vanilla believes it settled. Shapes the dwell test at
	-- groupaistatebesiege.lua:3073 and :3116. Vanilla rewrites it every time the
	-- squad completes a move, so it is self-healing.
	in_place_t = true,
	-- On a unit: its private tactics copy and lookup map. Restorable.
	tactics = true,
	tactics_map = true,
	-- On the assault task: the grenade window vanilla itself opens and closes.
	use_smoke = true,
	use_smoke_timer = true,
}

-- Deliberately NOT writable: task_data.target_areas[1]. Repointing it does direct
-- the assault, but groupaistatebesiege.lua:666 feeds the same field to
-- _find_spawn_group_near_area, so writing it also moves where reinforcements
-- spawn -- which this mod promises not to do. The threat model still chooses a
-- focus area; it is used to allocate jobs and is never written back.

-- Vanilla's own leader choice: highest rank in the squad. The tactics the assault
-- decision reads are this unit's, so this unit is the only one that needs editing.
local function leader_of(group)
	local best_rank, best
	for _, u_key in ipairs(U.keys_sorted(group.units)) do
		local u_data = group.units[u_key]
		if type(u_data) == "table" then
			local rank = U.num(u_data.rank, 0)
			if not best_rank or rank > best_rank then best_rank, best = rank, u_data end
		end
	end
	return best
end

-- Apply a plan. Returns a report: how many writes were made, which fields were
-- touched, and how many directives found nothing to apply to.
function SH.apply(plan, state, session)
	local report = { writes = 0, skipped = 0, fields = {}, retired = 0 }
	if type(plan) ~= "table" or type(state) ~= "table" then return report end

	-- Every cycle plans from scratch, so every cycle starts from vanilla's own
	-- tactics. Without this the denials compound: the snapshot re-reads an already
	-- stripped list, the squad reclassifies as incapable, and over a sustain phase
	-- every leader converges on an empty tactics list -- which also makes vanilla's
	-- `not tactics_map.ranged_fire` at :3116 permanently true, pushing every squad
	-- every cycle for the rest of the assault. Restoring first is the root fix.
	TM().restore_all(session)

	local groups = state._groups
	if type(groups) ~= "table" then return report end

	local function wrote(field)
		report.writes = report.writes + 1
		report.fields[field] = true
	end

	local t = U.num(state._t, 0)

	for _, id in ipairs(plan.group_order or {}) do
		local directive = plan.groups[id]
		local group = groups[id]

		if type(group) ~= "table" or type(directive) ~= "table" then
			report.skipped = report.skipped + 1
		else
			-- Withdrawal, through vanilla's own retire path. Nothing about the
			-- retire objective is the mod's to construct.
			if directive.withdraw then
				-- Not counted as a write: the mod sets no field here, it calls a
				-- vanilla function and vanilla decides what that means.
				if type(state._assign_group_to_retire) == "function"
					and U.try(state._assign_group_to_retire, state, group) then
					report.retired = report.retired + 1
				end
			else
				-- Narrow the leader to the right one of its own options.
				if directive.deny_tactics then
					local leader = leader_of(group)
					if leader and TM().deny(leader, directive.deny_tactics, session) > 0 then
						wrote("tactics")
						report.fields.tactics_map = true
					end
				end

				-- Release a committed squad by back-dating when vanilla believes
				-- it settled. Re-validated here rather than trusted: the writer is
				-- the last place this value can still be wrong.
				if directive.commit and directive.in_place_t ~= nil then
					local value = U.num(directive.in_place_t, nil)
					if value ~= nil and value <= t and value >= t - EPA.pacing.MAX_BACKDATE then
						if group.in_place_t ~= value then
							group.in_place_t = value
							wrote("in_place_t")
						end
					end
				end
			end
		end
	end

	local task = U.get(state, "_task_data", "assault")
	if type(task) == "table" then
		-- Open the grenade window for this entry, and re-arm it at vanilla's own
		-- floor so the next one cannot come sooner than the game permits.
		if plan.suppression and plan.suppression.open then
			if not task.use_smoke then
				task.use_smoke = true
				wrote("use_smoke")
			end
			local earliest = U.num(plan.suppression.earliest_next, nil)
			if earliest and task.use_smoke_timer ~= earliest then
				task.use_smoke_timer = earliest
				wrote("use_smoke_timer")
			end
			session.grenade_window_t = t
		end
	end

	return report
end

-- Put back everything the mod can put back, and forget the rest. Called at the
-- start of every cycle and on the transition to dormant. The fields not restored
-- here -- in_place_t and the grenade window -- are both fields vanilla recomputes
-- on its own (in_place_t at :2719 when a move completes, the grenade window at
-- :689), which is why they are safe to write at all.
function SH.restore(session)
	local restored = TM().restore_all(session)
	if restored > 0 then
		EPA.log:debug("restored tactics on %d units", restored)
	end
	return restored
end

return SH
