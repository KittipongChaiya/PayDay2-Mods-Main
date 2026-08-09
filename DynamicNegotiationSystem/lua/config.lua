-- Dynamic Negotiation System :: settings
--
-- Every balancing knob lives in SPEC, which is the single source of truth for the
-- menu, the defaults, the persisted file and the validation. Adding a knob means
-- adding one SPEC entry -- nothing else has to learn about it.
--
-- Two rules hold everywhere below:
--   * a value is never stored outside its documented range, whatever its source
--     (menu, settings file, another mod), so the pure layer never has to defend
--     against nonsense;
--   * a missing or corrupt settings file leaves the mod fully functional on
--     defaults. Persistence is a convenience, never a dependency.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local C = {}
DNS.config = C

C.FILE = "dynamic_negotiation_system.json"

-- type: "number" | "boolean". Numbers carry the range they are clamped into.
C.SPEC = {
	-- master ------------------------------------------------------------------
	enabled = { type = "boolean", default = true },

	-- what a hostage is worth --------------------------------------------------
	w_civilian       = { type = "number", default = 1.0, min = 0, max = 10 },
	w_police_hostage = { type = "number", default = 2.0, min = 0, max = 10 },
	w_converted      = { type = "number", default = 1.5, min = 0, max = 10 },

	-- how the pool turns into leverage -----------------------------------------
	-- the weighted pool at which leverage is exactly half: the saturation knee.
	half_value_pool = { type = "number", default = 4.0, min = 0.5, max = 50 },
	-- extra leverage per crew member in custody (there is something to trade for).
	demand_bonus    = { type = "number", default = 0.5, min = 0, max = 3 },

	-- how leverage runs out ----------------------------------------------------
	per_assault_decay = { type = "number", default = 0.12, min = 0, max = 1 },
	down_decay        = { type = "number", default = 0.04, min = 0, max = 1 },
	fatigue_max       = { type = "number", default = 0.80, min = 0, max = 1 },

	-- director state -----------------------------------------------------------
	drama_medium_mul = { type = "number", default = 0.90, min = 0, max = 1 },
	drama_high_mul   = { type = "number", default = 0.75, min = 0, max = 1 },

	-- difficulty: relief is scaled from _low (easiest) to _high (hardest).
	difficulty_mul_low  = { type = "number", default = 1.0, min = 0, max = 2 },
	difficulty_mul_high = { type = "number", default = 0.6, min = 0, max = 2 },

	-- lever caps ---------------------------------------------------------------
	max_extra_anticipation_s = { type = "number", default = 45, min = 0, max = 120 },
	max_extra_control_s      = { type = "number", default = 40, min = 0, max = 120 },
	max_force_soften         = { type = "number", default = 0.25, min = 0, max = 0.5 },
	-- the hard per-heist ceiling on time added by the two delay levers combined.
	max_total_extra_s        = { type = "number", default = 240, min = 0, max = 900 },

	-- trading under fire -------------------------------------------------------
	trade_under_fire = { type = "boolean", default = true },
	trade_engage     = { type = "number", default = 0.65, min = 0, max = 1 },
	trade_release    = { type = "number", default = 0.45, min = 0, max = 1 },

	-- leverage is spent, not free ----------------------------------------------
	spend_per_trade  = { type = "number", default = 0.25, min = 0, max = 1 },
	spend_recovery_s = { type = "number", default = 60, min = 5, max = 600 },

	-- game modes that want a lighter touch --------------------------------------
	crime_spree_scale = { type = "number", default = 0.5, min = 0, max = 1 },

	-- diagnostics --------------------------------------------------------------
	log_level = { type = "number", default = 0, min = 0, max = 4 },
}

-- The hysteresis band must never invert: an engage threshold at or below the
-- release threshold makes the trade lever toggle on every evaluation.
C.MIN_HYSTERESIS_BAND = 0.05

local values = {}

function C.defaults()
	local t = {}
	for key, spec in pairs(C.SPEC) do t[key] = spec.default end
	return t
end

function C.reset()
	values = C.defaults()
	DNS.log:set_level(values.log_level)
	return values
end

function C.get(key)
	if type(key) ~= "string" then return nil end
	if C.SPEC[key] == nil then return nil end
	return values[key]
end

-- A plain copy of the current settings, which is what the pure layer consumes.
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

-- Keep trade_engage above trade_release by at least the minimum band, moving the
-- value that was NOT just set so the user's own edit survives where it can.
--
-- Moving one value is not always enough: clamping it back into its own range can
-- leave the band collapsed (trade_engage = 0 cannot push trade_release to -0.05).
-- In that case the value that was just set is moved as well, because an inverted
-- or zero band is the one state the trade lever cannot run in -- it would flip the
-- countdown, and its network broadcast, on every evaluation.
local function enforce_hysteresis(just_set)
	local band = C.MIN_HYSTERESIS_BAND
	local engage_spec, release_spec = C.SPEC.trade_engage, C.SPEC.trade_release

	if values.trade_engage - values.trade_release >= band then return end

	if just_set == "trade_release" then
		values.trade_engage = U.clamp(values.trade_release + band, engage_spec.min, engage_spec.max)
		if values.trade_engage - values.trade_release < band then
			values.trade_release = U.clamp(values.trade_engage - band, release_spec.min, release_spec.max)
		end
	else
		values.trade_release = U.clamp(values.trade_engage - band, release_spec.min, release_spec.max)
		if values.trade_engage - values.trade_release < band then
			values.trade_engage = U.clamp(values.trade_release + band, engage_spec.min, engage_spec.max)
		end
	end
end

-- `defer_hysteresis` suppresses the band fix-up for this write. C.load uses it so
-- the invariant is settled once, after the whole file is applied: enforcing per key
-- makes the result depend on the order keys happen to appear in the file, which
-- silently rewrote a legitimately saved trade_release on every startup.
function C.set(key, v, defer_hysteresis)
	if type(key) ~= "string" then return false end
	local spec = C.SPEC[key]
	if not spec then
		DNS.log:debug("rejected unknown setting '%s'", tostring(key))
		return false
	end

	local coerced = coerce(spec, v)
	if coerced == nil then
		DNS.log:warn("rejected setting '%s': not a valid %s", key, spec.type)
		return false
	end

	values[key] = coerced
	if not defer_hysteresis then enforce_hysteresis(key) end
	if key == "log_level" then DNS.log:set_level(coerced) end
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
	if not ok then DNS.log:warn("could not write settings to %s", path) end
	return ok
end

-- Read the settings file over the current values. Unknown keys are discarded and
-- out-of-range values are clamped, so a file edited by hand (or written by an
-- older version) can never put the mod into a state the pure layer rejects.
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
		DNS.log:warn("settings file is not a JSON object; using defaults")
		return false
	end

	local applied = 0
	for key, raw in text:gmatch('"([%w_]+)"%s*:%s*([^,}]+)') do
		raw = raw:match("^%s*(.-)%s*$")
		local v
		if raw == "true" then v = true
		elseif raw == "false" then v = false
		else v = tonumber(raw) end

		if v ~= nil and C.set(key, v, true) then applied = applied + 1 end
	end

	-- Settle the hysteresis band once, now that every key in the file has been
	-- applied, so the outcome does not depend on the order they appeared in.
	enforce_hysteresis(nil)

	if applied == 0 then
		DNS.log:warn("settings file contained no usable values; using defaults")
		return false
	end
	return true
end

C.reset()
