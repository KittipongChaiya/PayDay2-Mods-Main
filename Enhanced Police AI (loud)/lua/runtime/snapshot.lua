-- Enhanced Police AI :: the engine boundary (read side)
--
-- The only module in the mod that touches the live game, and it only reads. It
-- converts the AI director's state into a tree of plain Lua values: no unit
-- objects, no area references, no userdata, no metatables. That single rule buys
-- three things at once --
--
--   * the decision core cannot accidentally mutate the game, because it never
--     holds anything that could be mutated;
--   * the core is deterministic and fully testable headless;
--   * everything the core decides is expressed in ids, which the write side
--     resolves back against the live state, so a unit that died between analysis
--     and application is a lookup miss rather than a dangling reference.
--
-- Every read is guarded. A game build or a mod that removes a field costs that
-- one signal; the capture always produces a usable snapshot.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local SNAP = {}
EPA.snapshot = SNAP

local function plain_pos(v)
	if type(v) ~= "table" and type(v) ~= "userdata" then return { x = 0, y = 0, z = 0 } end
	return {
		x = U.num(v.x, 0),
		y = U.num(v.y, 0),
		z = U.num(v.z, 0),
	}
end

local function nav_seg_of(entry)
	local tracker = entry and entry.tracker
	local seg = U.call(tracker, "nav_segment")
	return seg
end

--============================================================================
-- Areas
--============================================================================
-- Areas are captured lazily: only those a squad is standing in or heading to, plus
-- their immediate neighbours, plus any holding crew. The full area graph on a
-- large map is far bigger than any decision here needs.

local function capture_area(out, area, limit)
	if type(area) ~= "table" or area.id == nil then return nil end
	local id = area.id
	if out[id] then return id end
	if U.count(out) >= limit then return nil end

	local criminal_count, has_criminals = 0, false
	for _, c in pairs(U.get(area, "criminal", "units") or {}) do
		criminal_count = criminal_count + 1
		if not c.is_deployable then has_criminals = true end
	end

	local neighbours = {}
	for _, nb in pairs(area.neighbours or {}) do
		if type(nb) == "table" and nb.id ~= nil then neighbours[#neighbours + 1] = nb.id end
	end
	table.sort(neighbours, function(a, b) return tostring(a) < tostring(b) end)

	out[id] = {
		id = id,
		pos = plain_pos(area.pos),
		nav_seg = area.pos_nav_seg,
		criminal_count = criminal_count,
		police_count = U.count(U.get(area, "police", "units")),
		has_criminals = has_criminals or nil,
		is_safe = area.is_safe or nil,
		neighbours = neighbours,
	}
	return id
end

local function capture_area_and_neighbours(out, area, limit)
	local id = capture_area(out, area, limit)
	if not id then return nil end
	for _, nb in pairs(area.neighbours or {}) do
		capture_area(out, nb, limit)
	end
	return id
end

--============================================================================
-- Squads
--============================================================================
-- Mirrors vanilla's own leader choice (groupaistatebesiege.lua:3486): the highest
-- rank in the squad. That unit's tactics list is what vanilla's decision reads,
-- so it is what the mod shapes.

local function capture_group(group, areas, area_limit)
	local units, unit_count = {}, 0
	local leader_key, leader_rank, leader

	for _, u_key in ipairs(U.keys_sorted(group.units)) do
		local u_data = group.units[u_key]
		if type(u_data) == "table" then
			unit_count = unit_count + 1
			local rank = U.num(u_data.rank, 0)
			if not leader_rank or rank > leader_rank then
				leader_rank, leader_key, leader = rank, u_key, u_data
			end
			units[#units + 1] = {
				key = u_key,
				rank = rank,
				pos = plain_pos(u_data.m_pos),
				nav_seg = nav_seg_of(u_data),
				has_tactics = u_data.tactics ~= nil,
			}
		end
	end

	local tactics = U.copy_array(leader and leader.tactics) or {}
	local objective = group.objective or {}

	return {
		id = group.id,
		unit_count = unit_count,
		units = units,
		leader_key = leader_key,
		tactics = tactics,
		tactics_map = U.set_from_array(tactics),
		in_place_t = U.num(group.in_place_t, nil),
		is_chasing = group.is_chasing and true or nil,
		area_id = capture_area_and_neighbours(areas, objective.area, area_limit),
		pos = plain_pos(leader and leader.m_pos),
		objective = {
			type = objective.type,
			open_fire = objective.open_fire and true or nil,
			moving_out = objective.moving_out and true or nil,
			moving_in = objective.moving_in and true or nil,
			pushed = objective.pushed and true or nil,
			charge = objective.charge and true or nil,
			attitude = objective.attitude,
			tactic = objective.tactic,
			follow_unit_key = U.call(objective.follow_unit, "key"),
			assigned_t = U.num(objective.assigned_t, nil),
		},
	}
end

--============================================================================
-- Capture
--============================================================================

function SNAP.capture(state)
	local cfg = EPA.config
	local group_limit = cfg.get("budget_groups") or 24
	local criminal_limit = cfg.get("budget_criminals") or 8
	local area_limit = cfg.get("budget_areas") or 48

	local task = U.get(state, "_task_data", "assault") or {}
	local areas = {}

	local snap = {
		t = U.num(state and state._t, 0),
		phase = task.phase,
		assault_number = U.num(state and state._assault_number, 0),
		drama = U.num(U.get(state, "_drama_data", "amount"), 0),
		areas = areas,
		groups = {},
		group_order = {},
		criminals = {},
		criminal_order = {},
		active_criminal_count = 0,
		grenades = {
			available = task.use_smoke and true or false,
			timer = U.num(task.use_smoke_timer, 0),
			-- Vanilla's own floor on how often grenades may be spent
			-- (groupaistatebesiege.lua:3550). The mod uses the low end of this
			-- range rather than vanilla's random point in it, and never goes
			-- under it -- so suppression is frequent but never faster than the
			-- game itself permits.
			min_interval = U.num(
				U.get(rawget(_G, "tweak_data"), "group_ai", "smoke_and_flash_grenade_timeout", 1), 25),
		},
		truncated = nil,
		-- What was actually out there, before any budget capped the capture. The
		-- budget ladder needs to know the difference between "a busy map" and "a
		-- map so busy the analysis is not worth doing at all".
		counts = {
			groups_total = U.count(U.get(state, "_groups")),
			criminals_total = U.count(U.get(state, "_criminals")),
			areas = 0,
		},
	}

	-- Crew first: the areas they occupy are the ones every squad decision is
	-- about, so they get first claim on the area budget.
	local criminals = U.get(state, "_criminals") or {}
	for _, u_key in ipairs(U.keys_sorted(criminals)) do
		local c = criminals[u_key]
		if type(c) == "table" then
			if #snap.criminal_order >= criminal_limit then
				snap.truncated = true
				break
			end
			-- Vanilla's own definition of a threat: no status (or merely
			-- electrified) and not a deployable (groupaistatebesiege.lua:3161).
			local active = (c.status == nil or c.status == "electrified") and not c.is_deployable
			snap.criminals[u_key] = {
				key = u_key,
				status = c.status,
				active = active or nil,
				is_deployable = c.is_deployable or nil,
				pos = plain_pos(c.m_pos),
				nav_seg = nav_seg_of(c),
				-- register_criminal stores the area on the record itself
				-- (groupaistatebase.lua:1588), so it is read directly rather
				-- than matched by nav segment. The first version compared
				-- against area.pos_nav_seg, which is one representative segment
				-- of many (:4718 vs :4781), so it missed for most crew and every
				-- threat score collapsed to a tie.
				area_id = type(c.area) == "table" and c.area.id or nil,
				-- How much police force is already engaging this crew member.
				-- Maintained by the engine at groupaistatebase.lua:1222/:1231.
				engaged_force = U.num(c.engaged_force, 0),
			}
			snap.criminal_order[#snap.criminal_order + 1] = u_key
			if active then snap.active_criminal_count = snap.active_criminal_count + 1 end
		end
	end

	-- The assault's own target areas, so a squad's approach can be judged against
	-- where the director is actually pointing it.
	local targets = task.target_areas
	if type(targets) == "table" then
		for i = 1, #targets do
			local id = capture_area_and_neighbours(areas, targets[i], area_limit)
			if i == 1 then snap.target_area_id = id end
		end
	end

	local groups = U.get(state, "_groups") or {}
	for _, group_id in ipairs(U.keys_sorted(groups)) do
		local group = groups[group_id]
		-- Only spawned squads on an assault objective can be shaped; everything
		-- else belongs to a task this mod does not touch.
		if type(group) == "table" and group.has_spawned
			and U.get(group, "objective", "type") == "assault_area" then
			if #snap.group_order >= group_limit then
				snap.truncated = true
				break
			end
			group.id = group.id or group_id
			snap.groups[group_id] = capture_group(group, areas, area_limit)
			snap.group_order[#snap.group_order + 1] = group_id
		end
	end

	-- A crew member's own area may not be one the group walk captured; capture it
	-- now so its occupancy is available to the scoring.
	local criminals_live = U.get(state, "_criminals") or {}
	for _, u_key in ipairs(snap.criminal_order) do
		local c = snap.criminals[u_key]
		if c.area_id ~= nil and not areas[c.area_id] then
			capture_area(areas, criminals_live[u_key] and criminals_live[u_key].area, area_limit)
		end
	end
	snap.counts.areas = U.count(areas)

	return snap
end

return SNAP
