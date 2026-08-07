-- Auto Loot Bots :: destination discovery (dynamic, no map hardcoding)
--
-- Finds every place a bag can currently be secured, read fresh from the live
-- mission each scan so it tracks state changes and MOVING drop-offs (escape
-- vans, boats, helicopters) automatically:
--   A. enabled loot area triggers (the ground truth the game uses to secure)
--   B. loot-securing vehicles (van / car / boat / heli), by live loot-point pos
--   C. bag-carrying ziplines (deliver to the zipline end point)
--
-- Exotic transports (elevators, conveyors, scripted drops) that a heist uses to
-- move loot ultimately secure it at one of the triggers/vehicles above, so those
-- remain the reliable, per-map-free target set. Positions are re-read every call,
-- which is what makes moving destinations and mid-heist objective changes work.

local ALB = _G.AutoLootBots
local util = ALB.util
local nav = ALB.nav

ALB.destinations = ALB.destinations or {}
local destinations = ALB.destinations

-- Walk an element's on_executed list to find the ElementCarry that actually
-- secures loot, so deposit.lua can invoke it deterministically.
function destinations._resolve_secure_element(values)
	local list = values.on_executed
	if type(list) ~= "table" then return nil end
	for _, entry in ipairs(list) do
		local id = entry and entry.id
		if id and managers.mission and managers.mission.get_element_by_id then
			local target = managers.mission:get_element_by_id(id)
			local tv = target and target._values
			if tv and (tv.operation == "secure" or tv.operation == "secure_silent") then
				return target
			end
		end
	end
	return nil
end

function destinations._consider_area_element(el, out)
	local v = el._values
	if not v then return end
	if v.instigator ~= "loot" and v.instigator ~= "unique_loot" then return end
	if el.enabled and not el:enabled() then return end
	local pos = v.position
	if not pos then return end
	out[#out + 1] = {
		pos = pos,
		nav = nav.data_from_pos(pos),
		kind = "area",
		secure_element = destinations._resolve_secure_element(v),
		element = el,
	}
end

-- A. enabled loot area triggers -- enumerated from the live mission scripts.
function destinations._collect_area_triggers(out)
	local mission = managers.mission
	if not mission or not mission._scripts then return end
	for _, script in pairs(mission._scripts) do
		local groups = script._element_groups
		if groups then
			for _, cls in ipairs({ "ElementAreaTrigger", "ElementAreaReportTrigger" }) do
				local els = groups[cls]
				if els then
					for _, el in ipairs(els) do
						destinations._consider_area_element(el, out)
					end
				end
			end
		end
	end
end

-- _loot_points is a NAME-keyed hash of { object = <Object3D>, ... }; the vehicle
-- catches bags within ~100u of loot_point.object's world position.
function destinations._vehicle_loot_pos(v_unit, vd)
	local lps = vd._loot_points
	if type(lps) == "table" then
		for _, lp in pairs(lps) do
			if lp and lp.object and lp.object.position then
				return lp.object:position()
			end
		end
	end
	return v_unit:position()
end

-- B. loot-securing vehicles (covers vans, cars, boats and heli-as-vehicle).
-- Positions are read live, so a driving/relocating escape is tracked.
function destinations._collect_vehicles(out)
	if not managers.vehicle or not managers.vehicle.get_all_vehicles then return end
	for _, v_unit in ipairs(managers.vehicle:get_all_vehicles() or {}) do
		if util.is_alive(v_unit) and v_unit.vehicle_driving then
			local vd = v_unit:vehicle_driving()
			if vd and vd._secure_loot then
				local pos = destinations._vehicle_loot_pos(v_unit, vd)
				out[#out + 1] = { pos = pos, nav = nav.data_from_pos(pos), kind = "vehicle", unit = v_unit }
			end
		end
	end
end

-- C. bag-carrying ziplines -- deliver to the end point.
function destinations._collect_ziplines(out)
	if not _G.ZipLine or not ZipLine.ziplines then return end
	for _, z_unit in ipairs(ZipLine.ziplines) do
		if util.is_alive(z_unit) and z_unit.zipline then
			local zl = z_unit:zipline()
			local is_bag = zl and ((zl.is_usage_type_bag and zl:is_usage_type_bag())
				or (zl.is_usage_type_both and zl:is_usage_type_both()))
			if is_bag and zl.end_pos then
				local pos = zl:end_pos()
				out[#out + 1] = { pos = pos, nav = nav.data_from_pos(pos), kind = "zipline", unit = z_unit }
			end
		end
	end
end

function destinations.find_all()
	local out = {}
	util.try(function() destinations._collect_area_triggers(out) end, "area triggers")
	util.try(function() destinations._collect_vehicles(out) end, "vehicles")
	util.try(function() destinations._collect_ziplines(out) end, "ziplines")
	return out
end

-- Nearest nav-reachable destination by straight line (cheap first pass).
function destinations.nearest(from_pos, list)
	local best, best_d
	for _, d in ipairs(list) do
		if d.nav then
			local dist = util.dis(from_pos, d.pos)
			if not best_d or dist < best_d then
				best_d = dist
				best = d
			end
		end
	end
	return best
end

-- Route-aware best destination for a bag being carried from `from_pos`
-- (segment `from_seg`). Prefers the shortest *reachable* route; in Loud with
-- danger avoidance on, unsafe routes are only used if nothing safe is reachable.
function destinations.best_for(from_pos, from_seg, list)
	local best, best_len
	local best_unsafe, best_unsafe_len
	for _, d in ipairs(list) do
		if d.nav and d.nav.nav_seg then
			local r = nav.route(from_seg, d.nav.nav_seg, from_pos, d.nav.pos)
			if r.reachable then
				d._route = r
				if r.safe then
					if not best_len or r.length < best_len then best_len = r.length; best = d end
				else
					if not best_unsafe_len or r.length < best_unsafe_len then best_unsafe_len = r.length; best_unsafe = d end
				end
			end
		end
	end
	if best then return best end
	-- Nothing safe reachable: fall back to the shortest unsafe route, or the
	-- straight-line nearest if routing found nothing at all.
	if best_unsafe then return best_unsafe end
	return destinations.nearest(from_pos, list)
end
