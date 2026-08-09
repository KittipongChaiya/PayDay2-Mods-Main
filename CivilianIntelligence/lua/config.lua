-- Civilian Intelligence :: settings
--
-- Every behavioural knob lives in SPEC, which is the single source of truth for the
-- menu, the defaults, the persisted file and the validation. Adding a knob means
-- adding one SPEC entry -- nothing else has to learn about it.
--
-- Two rules hold everywhere below:
--   * a value is never stored outside its documented range, whatever its source
--     (menu, settings file, another mod), so the appraisal arithmetic never has to
--     defend against nonsense;
--   * a missing or corrupt settings file leaves the mod fully functional on
--     defaults. Persistence is a convenience, never a dependency.

local CI = _G.CivilianIntelligence
local U = CI.util

local C = {}
CI.config = C

C.FILE = "civilian_intelligence.json"

-- type: "number" | "boolean". Numbers carry the range they are clamped into.
--
-- `profile` is a number rather than a string so the whole persistence, menu and
-- validation machinery stays uniform; config/profiles.lua owns the mapping.
C.SPEC = {
	-- master -------------------------------------------------------------------
	enabled = { type = "boolean", default = true },
	profile = { type = "number", default = 1, min = 0, max = 2 },

	-- how confident a civilian becomes that something is wrong -------------------
	-- Each gain is how much a single percept of that kind adds to the accumulator
	-- that saturates into a 0..1 confidence. Sight of a masked, armed person is the
	-- least ambiguous thing a civilian can witness, so it is worth the most.
	-- There is no corpse gain: the callback that fed it turned out to be the notice
	-- hook of the `civ_enemy_cbt` LIVE-enemy attention setting, not a corpse notice.
	gain_sight    = { type = "number", default = 1.20, min = 0, max = 5 },
	gain_gunfire  = { type = "number", default = 0.90, min = 0, max = 5 },
	gain_distress = { type = "number", default = 0.35, min = 0, max = 5 },

	-- how long a memory lasts. Confidence decays by half every half_life_s, which
	-- is what lets a civilian calm down after a false alarm instead of staying
	-- permanently primed.
	half_life_s = { type = "number", default = 25, min = 1, max = 300 },

	-- the confidence above which a civilian is certain enough to act on the vanilla
	-- schedule. Below it they hesitate; at or above it the mod adds nothing.
	report_threshold = { type = "number", default = 0.62, min = 0, max = 1 },

	-- hesitation -- the two levers that can only ever add time --------------------
	react_delay_max_s  = { type = "number", default = 2.5, min = 0, max = 10 },
	report_delay_max_s = { type = "number", default = 4.0, min = 0, max = 15 },

	-- what a neighbour's panic is worth -------------------------------------------
	social_weight = { type = "number", default = 0.55, min = 0, max = 2 },
	-- the saturation knee: how many distressed neighbours count as "half a room".
	social_cap    = { type = "number", default = 3.0, min = 0.5, max = 20 },

	-- movement ---------------------------------------------------------------------
	-- symmetric spread on the vanilla run-away timer: widens the distribution
	-- without moving its mean, so hostage availability is unchanged on average.
	evac_delay_spread_s = { type = "number", default = 4.0, min = 0, max = 15 },

	-- intimidation ------------------------------------------------------------------
	-- how far personality may move compliance. 0 makes every civilian comply exactly
	-- as vanilla does.
	compliance_spread    = { type = "number", default = 0.45, min = 0, max = 1 },
	-- the hard ceiling: however defiant a civilian is, this many shouts always works.
	max_shouts_to_comply = { type = "number", default = 2, min = 1, max = 4 },

	-- personality intensity. At 0 every civilian is identical, which is the closest
	-- the mod gets to vanilla while still running.
	variation = { type = "number", default = 0.70, min = 0, max = 1 },

	-- performance --------------------------------------------------------------------
	-- above this many events in one frame the layer degrades to pass-through for the
	-- rest of that frame. Bounds the worst case: an explosion alerting a full room.
	max_events_per_frame = { type = "number", default = 32, min = 1, max = 512 },

	-- diagnostics ---------------------------------------------------------------------
	log_level = { type = "number", default = 0, min = 0, max = 4 },
}

local values = {}

function C.defaults()
	local t = {}
	for key, spec in pairs(C.SPEC) do t[key] = spec.default end
	return t
end

function C.reset()
	values = C.defaults()
	CI.log:set_level(values.log_level)
	return values
end

function C.get(key)
	if type(key) ~= "string" then return nil end
	if C.SPEC[key] == nil then return nil end
	return values[key]
end

-- A plain copy of the current settings, which is what the decision layer consumes.
-- A copy rather than a live view so a decision pass can never mutate settings.
function C.snapshot()
	local t = {}
	for key in pairs(C.SPEC) do t[key] = values[key] end
	return t
end

-- Coerce and validate one value against its spec. Returns the storable value, or
-- nil when the value cannot be made to fit (wrong type, NaN, infinity).
local function coerce(spec, v)
	if spec.type == "boolean" then
		if type(v) == "boolean" then return v end
		if v == "on" then return true end
		if v == "off" then return false end
		return nil
	end
	if type(v) == "boolean" then return nil end
	local n = U.num(v, nil)
	if n == nil then return nil end
	return U.clamp(n, spec.min, spec.max)
end

function C.set(key, v)
	if type(key) ~= "string" then return false end
	local spec = C.SPEC[key]
	if not spec then
		CI.log:debug("rejected unknown setting '%s'", tostring(key))
		return false
	end

	local coerced = coerce(spec, v)
	if coerced == nil then
		CI.log:warn("rejected setting '%s': not a valid %s", key, spec.type)
		return false
	end

	values[key] = coerced
	if key == "log_level" then CI.log:set_level(coerced) end
	return true
end

--============================================================================
-- persistence
--============================================================================
-- Settings are a flat map of numbers and booleans, so a flat JSON object is the
-- whole format. Hand-rolled rather than pulled from a library: it is twenty lines,
-- and the mod must not depend on any framework being installed.

function C.save_path()
	local base = rawget(_G, "SavePath")
	if type(base) ~= "string" then return nil end
	return base .. C.FILE
end

function C.save()
	local path = C.save_path()
	if not path then return false end

	local parts = {}
	for key in pairs(C.SPEC) do
		local v = values[key]
		if type(v) == "boolean" then
			parts[#parts + 1] = string.format('"%s":%s', key, tostring(v))
		elseif type(v) == "number" then
			parts[#parts + 1] = string.format('"%s":%.6g', key, v)
		end
	end
	table.sort(parts) -- stable file contents make a diff meaningful

	local ok = U.try(function()
		local fh = assert(io.open(path, "w"))
		fh:write("{" .. table.concat(parts, ",") .. "}")
		fh:close()
	end)
	if not ok then CI.log:warn("could not write settings to %s", path) end
	return ok
end

-- Read the settings file over the current values. Unknown keys are discarded and
-- out-of-range values are clamped, so a file edited by hand (or written by an older
-- version) can never put the mod into a state the decision layer rejects.
-- Returns true only if a well-formed file was actually applied.
function C.load()
	local path = C.save_path()
	if not path then return false end

	local ok, text = U.try(function()
		local fh = io.open(path, "r")
		if not fh then return nil end
		local body = fh:read("*a")
		fh:close()
		return body
	end)
	if not ok or type(text) ~= "string" then return false end

	text = text:match("^%s*(.-)%s*$")
	if text:sub(1, 1) ~= "{" or text:sub(-1) ~= "}" then
		CI.log:warn("settings file is not a JSON object; using defaults")
		return false
	end

	local applied = 0
	for key, raw in text:gmatch('"([%w_]+)"%s*:%s*([^,}]+)') do
		raw = raw:match("^%s*(.-)%s*$")
		local v
		if raw == "true" then v = true
		elseif raw == "false" then v = false
		else v = tonumber(raw) end

		if v ~= nil and C.set(key, v) then applied = applied + 1 end
	end

	if applied == 0 then
		CI.log:warn("settings file contained no usable values; using defaults")
		return false
	end
	return true
end

C.reset()
