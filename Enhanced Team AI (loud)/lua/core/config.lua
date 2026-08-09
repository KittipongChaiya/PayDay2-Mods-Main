-- Enhanced Team AI (loud) :: settings
--
-- One schema table is the single source of truth: it declares every setting's
-- type, default and permitted range, and validation, persistence, the options
-- page and the test that proves the options page is complete all read from it.
-- Adding a setting in one place is the whole job.
--
-- Persistence is a flat `key <TAB> type <TAB> value` text file, deliberately not
-- executable Lua. Loading a settings file must never be able to run code, and a
-- file written by a newer version must degrade to "unknown keys ignored, known
-- keys clamped" rather than to a crash on the loading screen.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local E = ETAL.events

local C = {}

C.SAVE_FILE = "enhanced_team_ai_loud.txt"

-- type: "boolean" | "number" | "enum"
-- category is used by the options page to group the settings.
C.SCHEMA = {
	--- master --------------------------------------------------------------
	enabled = { type = "boolean", default = true, category = "general" },
	profile = {
		type = "enum",
		default = "balanced",
		values = { "vanilla_plus", "balanced", "tactical" },
		category = "general",
	},

	--- behaviours, each independently switchable ---------------------------
	targeting = { type = "boolean", default = true, category = "behaviour" },
	focus_fire = { type = "boolean", default = true, category = "behaviour" },
	special_priority = { type = "boolean", default = true, category = "behaviour" },
	suppression_awareness = { type = "boolean", default = true, category = "behaviour" },
	cover = { type = "boolean", default = true, category = "behaviour" },
	positioning = { type = "boolean", default = true, category = "behaviour" },
	flanking = { type = "boolean", default = true, category = "behaviour" },
	retreat = { type = "boolean", default = true, category = "behaviour" },
	player_protection = { type = "boolean", default = true, category = "behaviour" },

	--- tuning --------------------------------------------------------------
	-- How often the commander re-plans. Faster is not better: the bots' own
	-- detection cadence is the floor on how quickly anything can change.
	tick_interval = { type = "number", default = 0.25, min = 0.1, max = 1, step = 0.05, category = "tuning" },
	-- Per-tick wall-clock ceiling before the shed ladder starts.
	budget_ms = { type = "number", default = 1, min = 0.25, max = 5, step = 0.25, category = "tuning" },
	-- Minimum seconds between focus-target switches, per bot. This is burst
	-- discipline: vanilla re-picks freely and throws away half-fired bursts.
	focus_switch_cooldown = { type = "number", default = 0.8, min = 0, max = 3, step = 0.1, category = "tuning" },
	-- How strongly the crew converges on one target. 0 is vanilla-like
	-- independence, 1 is everyone on the same enemy.
	focus_concentration = { type = "number", default = 0.6, min = 0, max = 1, step = 0.05, category = "tuning" },
	-- Threats beyond this are not modelled at all.
	threat_horizon = { type = "number", default = 2500, min = 500, max = 4000, step = 100, category = "tuning" },
	-- Hard cap on the threat snapshot, so a 40-cop assault cannot grow the tick.
	max_threats = { type = "number", default = 24, min = 4, max = 48, step = 1, category = "tuning" },
	-- Radius around a human player inside which a threat counts as "on them".
	protect_radius = { type = "number", default = 900, min = 200, max = 2000, step = 50, category = "tuning" },

	--- diagnostics ---------------------------------------------------------
	log_level = { type = "number", default = 1, min = 0, max = 5, step = 1, category = "debug" },
}

C._values = {}

--- Validation ---------------------------------------------------------------

-- Returns the value to store, or nil if it must be refused.
function C:_coerce(key, value)
	local spec = self.SCHEMA[key]
	if not spec then return nil end

	if spec.type == "boolean" then
		if type(value) ~= "boolean" then return nil end
		return value
	elseif spec.type == "number" then
		if type(value) ~= "number" then return nil end
		return U.clamp(value, spec.min, spec.max)
	elseif spec.type == "enum" then
		if type(value) ~= "string" then return nil end
		for _, permitted in ipairs(spec.values) do
			if permitted == value then return value end
		end
		return nil
	end
	return nil
end

--- Access ------------------------------------------------------------------

function C:get(key)
	local spec = self.SCHEMA[key]
	if not spec then return nil end
	local v = self._values[key]
	if v == nil then return spec.default end
	return v
end

-- Returns the value actually applied, or nil if the write was refused.
function C:set(key, value, opts)
	local coerced = self:_coerce(key, value)
	if coerced == nil then
		if L then L:debug(L.SUB.config, "refused %s = %s", tostring(key), tostring(value)) end
		return nil
	end

	if self:get(key) == coerced then return coerced end

	self._values[key] = coerced

	if key == "log_level" and L then L:set_level(coerced) end

	if E and not (opts and opts.silent) then
		E:publish("config_changed", key, coerced)
	end
	return coerced
end

function C:reset()
	self._values = {}
	if L then L:set_level(self:get("log_level")) end
	if E then E:publish("config_reset") end
end

-- Sorted key list, so the options page and the save file are both stable.
function C:keys()
	local out = {}
	for key in pairs(self.SCHEMA) do out[#out + 1] = key end
	table.sort(out)
	return out
end

function C:keys_in_category(category)
	local out = {}
	for _, key in ipairs(self:keys()) do
		if self.SCHEMA[key].category == category then out[#out + 1] = key end
	end
	return out
end

--- Persistence --------------------------------------------------------------

function C:_path()
	local base = _G.SavePath
	if type(base) ~= "string" then return nil end
	return base .. self.SAVE_FILE
end

function C:save()
	local path = self:_path()
	if not path then return false end

	-- A settings directory we cannot write to is a thing to report, not to raise
	-- about: the mod runs perfectly well on defaults.
	local fh, err = io.open(path, "w")
	if not fh then
		U.report("config.save", err)
		return false
	end

	local ok = U.try("config.save", function()
		for _, key in ipairs(self:keys()) do
			local spec = self.SCHEMA[key]
			local value = self:get(key)
			fh:write(string.format("%s\t%s\t%s\n", key, spec.type, tostring(value)))
		end
		fh:close()
	end)
	return ok
end

local function parse_value(spec, raw)
	if spec.type == "boolean" then
		if raw == "true" then return true end
		if raw == "false" then return false end
		return nil
	elseif spec.type == "number" then
		return tonumber(raw)
	end
	return raw
end

function C:load()
	local path = self:_path()
	if not path then return false end

	local fh = io.open(path, "r")
	if not fh then return false end

	local applied = 0
	local ok = U.try("config.load", function()
		for line in fh:lines() do
			local key, _, raw = line:match("^([%w_]+)\t([%w_]+)\t(.*)$")
			local spec = key and self.SCHEMA[key]
			if spec then
				local value = parse_value(spec, raw)
				if value ~= nil and self:set(key, value, { silent = true }) ~= nil then
					applied = applied + 1
				end
			end
		end
	end)
	fh:close()

	if L then L:info(L.SUB.config, "loaded %d setting(s)", applied) end
	if E then E:publish("config_loaded", applied) end
	return ok
end

if ETAL then ETAL.config = C end

return C
