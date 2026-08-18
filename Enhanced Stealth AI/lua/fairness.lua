-- Enhanced Stealth AI -- fairness contract (plan r2 §3).
--
-- This module is the mod's conscience. Every anomaly passes through admit(),
-- every perception number passes through clamp_detection(), and every board
-- record passes through assert_record_clean().
--
-- Engine-free by construction so the test harness exercises the real code.

local ESAI = _G.EnhancedStealthAI
local Profiles = ESAI.Profiles

local Fairness = {}

ESAI.Fairness = Fairness

-- ---------------------------------------------------------------------------
-- Numeric clamps (plan r2 §3, table "Numeric clamps")
-- ---------------------------------------------------------------------------

Fairness.CLAMPS = {
	-- Human simple reaction time. Vanilla stealth floor is 0.2.
	delay_min_floor = 0.15,

	-- Vanilla stealth angle_max is 60 (a 120 deg cone). +6 max.
	angle_max_ceiling = 66,

	-- Vanilla stealth dis_max is 4000. +10% max.
	dis_max_ceiling = 4400,

	-- Never let max delay drop below this; it is what makes distant/off-axis
	-- contacts slow to resolve, which is the player's main escape window.
	delay_max_floor = 1.5,

	-- Response bounds.
	max_concurrent_ceiling = 3,
	anomaly_lifetime_ceiling = 60,
	dispatch_delay_floor = 2.0,
	lost_contact_threshold_floor = 0.4,
	dispatch_radius_ceiling = 6000,
	pager_calls_ceiling = 3
}

-- ---------------------------------------------------------------------------
-- Legal knowledge sources (plan r2 §3, "exhaustive whitelist")
-- ---------------------------------------------------------------------------

Fairness.LEGAL_SOURCES = {
	-- E3: a guard's own LOS-gated notice_progress decayed away.
	lost_contact = true,

	-- E4: a pager bluff that the dispatcher accepted.
	pager_bluff = true,

	-- E5: a camera near-miss that met the band-5 threshold.
	camera_handoff = true,

	-- X1 (experimental, default off): a guard's own missed check-in.
	missed_checkin = true
}

-- Field names that must never appear in a board record. Reading any of these
-- would mean the record carries a handle back to a live player or to vanilla's
-- omniscient criminal bookkeeping (groupaistatebase.lua:1169-1194).
Fairness.FORBIDDEN_RECORD_KEYS = {
	unit = true,
	units = true,
	u_key = true,
	suspect_key = true,
	criminal_record = true,
	criminal = true,
	tracker = true,
	nav_tracker = true,
	attention = true,
	attention_obj = true,
	handler = true,
	movement = true,
	m_pos = true
}

function Fairness.admit(source)
	return Fairness.LEGAL_SOURCES[source] == true
end

-- ---------------------------------------------------------------------------
-- Perception clamping
-- ---------------------------------------------------------------------------

local function clampf(v, lo, hi)
	if lo and v < lo then
		return lo
	end

	if hi and hi < v then
		return hi
	end

	return v
end

-- Returns a NEW table. Never mutates the argument, and never mutates the
-- vanilla preset the caller copied from (charactertweakdata.lua:9730 aliases
-- presets.detection.guard.ntl to presets.detection.normal.ntl -- mutating in
-- place would change detection for every character type in the game).
function Fairness.clamp_detection(tuning)
	local c = Fairness.CLAMPS

	local delay_min = clampf(tuning.delay_min or Profiles.VANILLA_NTL.delay_min, c.delay_min_floor, nil)
	local delay_max = clampf(tuning.delay_max or Profiles.VANILLA_NTL.delay_max, c.delay_max_floor, nil)

	if delay_max < delay_min then
		delay_max = delay_min
	end

	return {
		dis_max = clampf(tuning.dis_max or Profiles.VANILLA_NTL.dis_max, nil, c.dis_max_ceiling),
		angle_max = clampf(tuning.angle_max or Profiles.VANILLA_NTL.angle_max, nil, c.angle_max_ceiling),
		delay_min = delay_min,
		delay_max = delay_max
	}
end

-- ---------------------------------------------------------------------------
-- Profile validation
-- ---------------------------------------------------------------------------

function Fairness.validate_profile(p)
	local c = Fairness.CLAMPS
	local errs = {}

	local function chk(cond, fmt, ...)
		if not cond then
			table.insert(errs, string.format(fmt, ...))
		end
	end

	chk(p.delay_min >= c.delay_min_floor, "%s: delay_min %.3f below human floor %.2f", p.id, p.delay_min, c.delay_min_floor)
	chk(p.delay_max >= c.delay_max_floor, "%s: delay_max %.3f below floor %.2f", p.id, p.delay_max, c.delay_max_floor)
	chk(p.angle_max <= c.angle_max_ceiling, "%s: angle_max %d above ceiling %d", p.id, p.angle_max, c.angle_max_ceiling)
	chk(p.dis_max <= c.dis_max_ceiling, "%s: dis_max %d above ceiling %d", p.id, p.dis_max, c.dis_max_ceiling)

	chk(p.max_concurrent <= c.max_concurrent_ceiling, "%s: max_concurrent %d above ceiling %d", p.id, p.max_concurrent, c.max_concurrent_ceiling)
	chk(p.anomaly_lifetime <= c.anomaly_lifetime_ceiling, "%s: anomaly_lifetime %d above ceiling %d", p.id, p.anomaly_lifetime, c.anomaly_lifetime_ceiling)
	chk(p.dispatch_delay >= c.dispatch_delay_floor, "%s: dispatch_delay %.2f below floor %.2f", p.id, p.dispatch_delay, c.dispatch_delay_floor)
	chk(p.lost_contact_threshold >= c.lost_contact_threshold_floor, "%s: lost_contact_threshold %.2f below floor %.2f", p.id, p.lost_contact_threshold, c.lost_contact_threshold_floor)
	chk(p.dispatch_radius <= c.dispatch_radius_ceiling, "%s: dispatch_radius %d above ceiling %d", p.id, p.dispatch_radius, c.dispatch_radius_ceiling)
	chk(p.pager_calls <= c.pager_calls_ceiling, "%s: pager_calls %d above ceiling %d", p.id, p.pager_calls, c.pager_calls_ceiling)

	-- Anti-superhuman check against vanilla's OWN alarmed profile.
	local vi = Profiles.VANILLA_IDLE

	chk(p.angle_max <= 0.55 * vi.angle_max, "%s: angle_max %d exceeds 55%% of vanilla alarmed (%d)", p.id, p.angle_max, 0.55 * vi.angle_max)
	chk(p.dis_max <= 0.45 * vi.dis_max, "%s: dis_max %d exceeds 45%% of vanilla alarmed (%d)", p.id, p.dis_max, 0.45 * vi.dis_max)

	return #errs == 0, errs
end

-- Scale factors between the weakest and strongest profile. Used by the
-- response-dominance invariant (plan r2 §5.3).
function Fairness.profile_scales()
	local lo = Profiles.DEFS[Profiles.ORDER[1]]
	local hi = Profiles.DEFS[Profiles.ORDER[#Profiles.ORDER]]

	-- Levers where "bigger number" means "stronger response".
	local response = {
		anomaly_lifetime = hi.anomaly_lifetime / lo.anomaly_lifetime,
		investigate_dwell = hi.investigate_dwell / lo.investigate_dwell,
		max_concurrent = hi.max_concurrent / lo.max_concurrent,
		dispatch_radius = hi.dispatch_radius / lo.dispatch_radius,
		-- Inverted: a SMALLER delay is a stronger response.
		dispatch_delay = lo.dispatch_delay / hi.dispatch_delay
	}

	local perception = {
		dis_max = hi.dis_max / lo.dis_max,
		angle_max = hi.angle_max / lo.angle_max,
		-- Inverted: a SMALLER reaction floor is sharper perception.
		delay_min = lo.delay_min / hi.delay_min
	}

	local min_response, max_perception = math.huge, 0

	for _, v in pairs(response) do
		min_response = math.min(min_response, v)
	end

	for _, v in pairs(perception) do
		max_perception = math.max(max_perception, v)
	end

	return min_response, max_perception, response, perception
end

function Fairness.validate_all()
	local all_errs = {}

	for _, id in ipairs(Profiles.ORDER) do
		local ok, errs = Fairness.validate_profile(Profiles.DEFS[id])

		if not ok then
			for _, e in ipairs(errs) do
				table.insert(all_errs, e)
			end
		end
	end

	local min_response, max_perception = Fairness.profile_scales()

	if min_response <= 2.0 then
		table.insert(all_errs, string.format("response dominance lost: weakest response lever scales %.2fx, need > 2.0x", min_response))
	end

	if max_perception >= 1.15 then
		table.insert(all_errs, string.format("perception drift: strongest perception lever scales %.2fx, need < 1.15x", max_perception))
	end

	return #all_errs == 0, all_errs
end

-- ---------------------------------------------------------------------------
-- Structural anti-tracking guarantee (plan r2 §3.1 rule 3)
-- ---------------------------------------------------------------------------

-- A board record may hold only plain scalars. No userdata (Vector3, Unit), no
-- table that could carry a live handle, no key that names a player or a
-- criminal record. This makes it STRUCTURALLY impossible for downstream code to
-- follow a target, rather than merely forbidden by policy.
function Fairness.assert_record_clean(record)
	if type(record) ~= "table" then
		return false, "record is not a table"
	end

	for k, v in pairs(record) do
		if type(k) ~= "string" then
			return false, "record key is not a string: " .. tostring(k)
		end

		if Fairness.FORBIDDEN_RECORD_KEYS[k] then
			return false, "record carries forbidden key: " .. k
		end

		local tv = type(v)

		if tv == "userdata" then
			return false, "record field '" .. k .. "' is userdata (live engine handle)"
		end

		if tv == "function" or tv == "thread" then
			return false, "record field '" .. k .. "' is a " .. tv
		end

		if tv == "table" then
			return false, "record field '" .. k .. "' is a table; records must be flat scalars"
		end
	end

	return true
end
