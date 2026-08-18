-- Enhanced Stealth AI -- configuration.
--
-- PERSISTENCE BOUNDARY (plan r2 §4.6): this file may persist USER SETTINGS and
-- nothing else. It has a closed four-key schema, enforced on both read and
-- write by assert_no_gameplay_state(). No gameplay state, no anomaly memory, no
-- alert history, no cross-heist anything. The Anomaly Board is never serialised.
--
-- Deliberately does NOT use json or any other library: the schema is four flat
-- scalars, so a trivial key=value format keeps the mod dependency-free.

local ESAI = _G.EnhancedStealthAI
local Profiles = ESAI.Profiles
local Log = ESAI.Log

local Config = {}

ESAI.Config = Config

Config.FILE_NAME = "enhanced_stealth_ai.cfg"

-- The closed schema. Adding a key here without updating the plan is a scope
-- violation; assert_no_gameplay_state() is what catches it.
Config.SCHEMA = {
	profile = "string",
	log_level = "string",
	enable_x1_missed_checkin = "boolean",
	enable_e5_camera_handoff = "boolean"
}

Config.DEFAULTS = {
	profile = "vanilla_plus",
	log_level = "warn",

	-- X1 is EXPERIMENTAL and ships OFF (plan r2 §2.3, acceptance 9d).
	enable_x1_missed_checkin = false,

	-- May only ever DISABLE E5 below what the profile grants; never enable it
	-- beyond the profile (plan r2 §4.6 "within profile bounds").
	enable_e5_camera_handoff = true
}

Config._data = nil

local function fresh_defaults()
	local t = {}

	for k, v in pairs(Config.DEFAULTS) do
		t[k] = v
	end

	return t
end

-- ---------------------------------------------------------------------------
-- Validation
-- ---------------------------------------------------------------------------

function Config.validate_pair(key, value)
	local want = Config.SCHEMA[key]

	if not want then
		return false, "unknown key: " .. tostring(key)
	end

	if type(value) ~= want then
		return false, string.format("key '%s' expects %s, got %s", key, want, type(value))
	end

	if key == "profile" and not Profiles.exists(value) then
		return false, "unknown profile: " .. tostring(value)
	end

	if key == "log_level" and Log.LEVELS[value] == nil then
		return false, "unknown log level: " .. tostring(value)
	end

	return true
end

-- Acceptance criterion 9e. Fails if the config carries anything beyond the
-- four declared setting keys.
function Config:assert_no_gameplay_state()
	local data = self._data or {}
	local errs = {}

	for k, v in pairs(data) do
		local ok, err = Config.validate_pair(k, v)

		if not ok then
			table.insert(errs, err)
		end
	end

	for k in pairs(Config.SCHEMA) do
		if data[k] == nil then
			table.insert(errs, "missing key: " .. k)
		end
	end

	return #errs == 0, errs
end

-- ---------------------------------------------------------------------------
-- Accessors
-- ---------------------------------------------------------------------------

function Config:get(key)
	if not self._data then
		self._data = fresh_defaults()
	end

	return self._data[key]
end

function Config:set(key, value)
	local ok, err = Config.validate_pair(key, value)

	if not ok then
		Log:warn("rejected config write -- %s", err)

		return false
	end

	if not self._data then
		self._data = fresh_defaults()
	end

	self._data[key] = value

	if key == "log_level" then
		Log:set_level(value)
	end

	return true
end

function Config:profile_id()
	return self:get("profile")
end

function Config:profile()
	return Profiles.get(self:get("profile")) or Profiles.get(Config.DEFAULTS.profile)
end

function Config:x1_enabled()
	return self:get("enable_x1_missed_checkin") == true
end

-- E5 is the AND of the profile grant and the user toggle, so the toggle can
-- only ever narrow the profile, never widen it.
function Config:e5_enabled()
	return self:profile().src_camera == true and self:get("enable_e5_camera_handoff") == true
end

function Config:e4_enabled()
	return self:profile().src_pager_bluff == true
end

function Config:e3_enabled()
	return self:profile().src_lost_contact == true
end

-- ---------------------------------------------------------------------------
-- Persistence (settings only)
-- ---------------------------------------------------------------------------

local function file_path()
	local base = _G.SavePath

	if not base then
		return nil
	end

	return base .. Config.FILE_NAME
end

local function serialise(data)
	-- Stable key order so the file does not churn between saves.
	local keys = {}

	for k in pairs(Config.SCHEMA) do
		table.insert(keys, k)
	end

	table.sort(keys)

	local lines = {}

	for _, k in ipairs(keys) do
		local v = data[k]

		if v ~= nil then
			table.insert(lines, string.format("%s=%s", k, tostring(v)))
		end
	end

	return table.concat(lines, "\n") .. "\n"
end

local function deserialise(text)
	local out = {}

	for line in string.gmatch(text, "[^\r\n]+") do
		local k, v = string.match(line, "^%s*([%w_]+)%s*=%s*(.-)%s*$")

		if k and v then
			local want = Config.SCHEMA[k]

			if want == "boolean" then
				if v == "true" then
					out[k] = true
				elseif v == "false" then
					out[k] = false
				end
			elseif want == "string" then
				out[k] = v
			end
			-- Unknown keys are dropped on purpose: a stale or hand-edited file
			-- can never smuggle gameplay state back in.
		end
	end

	return out
end

function Config:load()
	self._data = fresh_defaults()

	local path = file_path()

	if not path then
		Log:set_level(self._data.log_level)

		return false
	end

	local f = io.open(path, "r")

	if not f then
		Log:set_level(self._data.log_level)

		return false
	end

	local text = f:read("*all")

	f:close()

	if not text then
		Log:set_level(self._data.log_level)

		return false
	end

	local parsed = deserialise(text)

	for k, v in pairs(parsed) do
		local ok = Config.validate_pair(k, v)

		if ok then
			self._data[k] = v
		else
			Log:warn("dropping invalid saved setting '%s'", tostring(k))
		end
	end

	Log:set_level(self._data.log_level)

	local clean, errs = self:assert_no_gameplay_state()

	if not clean then
		Log:warn("config failed its own schema check: %s", table.concat(errs, "; "))
	end

	return true
end

function Config:save()
	if not self._data then
		return false
	end

	local clean, errs = self:assert_no_gameplay_state()

	if not clean then
		-- Refuse to write rather than persist something out of scope.
		Log:warn("refusing to save config: %s", table.concat(errs, "; "))

		return false
	end

	local path = file_path()

	if not path then
		return false
	end

	local f = io.open(path, "w")

	if not f then
		Log:warn("could not open config for writing: %s", tostring(path))

		return false
	end

	f:write(serialise(self._data))
	f:close()

	return true
end
