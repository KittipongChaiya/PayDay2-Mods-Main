-- Enhanced Police AI :: settings
--
-- One spec table is the single source of truth: it declares every setting's kind,
-- range, default and localization id, and everything else -- validation, the menu,
-- persistence, the preset table and the coverage test -- is derived from it. Adding
-- a setting means adding one row.
--
-- Values arrive from a hand-editable file and from menu callbacks, so set() is a
-- boundary: an invalid value is rejected and the previous one kept. Numbers are the
-- exception -- they clamp, because a menu slider at its limit is a legitimate
-- intent, not a typo.
--
-- Persistence is a flat scalar table written as minimal JSON. There is no
-- dependency on any serialization library, and no nested structure to go wrong.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local C = {}
EPA.config = C

C.PRESET_NAMES = { "restrained", "tactical", "relentless", "custom" }
C.LOG_LEVELS = { "off", "error", "warn", "info", "debug" }

-- kind: "bool" | "number" | "int" | "enum"
-- tunable: true for the intensity dials a preset owns. Changing one by hand moves
-- the preset to "custom"; toggles and plumbing settings are orthogonal to it.
C.spec = {
	enabled = {
		kind = "bool", default = true, desc_id = "epa_set_enabled",
	},
	preset = {
		kind = "enum", default = "tactical", values = C.PRESET_NAMES, desc_id = "epa_set_preset",
	},

	-- Subsystem toggles. All on by default: the mod is meant to be capable.
	-- Four settings were removed after the audit: `flanking` and
	-- `max_flank_elements` (the mod cannot induce a flank -- see tactics/plan.lua),
	-- `target_priority` (its only game-visible effect moved spawn selection), and
	-- `adaptation` + `commit_window` (neither had a working lever behind it).
	coordination = { kind = "bool", default = true, desc_id = "epa_set_coordination" },
	suppression = { kind = "bool", default = true, desc_id = "epa_set_suppression" },
	breaching = { kind = "bool", default = true, desc_id = "epa_set_breaching" },
	regroup = { kind = "bool", default = true, desc_id = "epa_set_regroup" },
	pacing = { kind = "bool", default = true, desc_id = "epa_set_pacing" },

	-- Intensity dials, owned by the presets.
	aggression = {
		kind = "number", default = 0.7, min = 0, max = 1, tunable = true,
		desc_id = "epa_set_aggression",
	},
	retire_strength_ratio = {
		kind = "number", default = 0.34, min = 0, max = 0.9, tunable = true,
		desc_id = "epa_set_retire_strength_ratio",
	},

	-- Plumbing.
	log_level = {
		kind = "enum", default = "off", values = C.LOG_LEVELS, desc_id = "epa_set_log_level",
	},
	budget_groups = { kind = "int", default = 24, min = 4, max = 64, desc_id = "epa_set_budget_groups" },
	budget_criminals = { kind = "int", default = 8, min = 1, max = 16, desc_id = "epa_set_budget_criminals" },
	budget_areas = { kind = "int", default = 48, min = 8, max = 256, desc_id = "epa_set_budget_areas" },
}

-- What each named preset means. Only tunables appear here; a preset never touches
-- a subsystem toggle, so switching intensity cannot silently re-enable something
-- the user turned off.
C.PRESETS = {
	restrained = { aggression = 0.35, retire_strength_ratio = 0.45 },
	tactical = { aggression = 0.7, retire_strength_ratio = 0.34 },
	relentless = { aggression = 1, retire_strength_ratio = 0.2 },
}

C.values = {}

function C.save_file()
	local dir = rawget(_G, "SavePath") or ""
	return dir .. "enhanced_police_ai.json"
end

-- Coerce a candidate to a valid value for `entry`, or nil if it cannot be one.
local function coerce(entry, v)
	if entry.kind == "bool" then
		if type(v) == "boolean" then return v end
		return nil
	elseif entry.kind == "number" or entry.kind == "int" then
		local n = U.num(v, nil)
		if n == nil then return nil end
		n = U.clamp(n, entry.min, entry.max)
		if entry.kind == "int" then n = math.floor(n + 0.5) end
		return n
	elseif entry.kind == "enum" then
		if type(v) ~= "string" then return nil end
		if U.index_of(entry.values, v) then return v end
		return nil
	end
	return nil
end

function C.get(key)
	return C.values[key]
end

-- Apply a value. Returns the value now in effect for the key, or nil for an
-- unknown key -- so a caller can tell "rejected" (old value back) from "no such
-- setting" (nil) without a second call.
function C.set(key, value, _internal)
	local entry = C.spec[key]
	if not entry then return nil end

	local coerced = coerce(entry, value)
	if coerced == nil then return C.values[key] end

	C.values[key] = coerced

	if key == "log_level" then
		EPA.log:set_level(coerced)
	end

	-- A hand-edited intensity dial no longer matches a named preset.
	if entry.tunable and not _internal then
		C.values.preset = "custom"
	end

	return coerced
end

function C.apply_preset(name)
	local preset = C.PRESETS[name]
	if not preset then return nil end
	for key, value in pairs(preset) do
		C.set(key, value, true)
	end
	C.values.preset = name
	return name
end

function C.defaults()
	local out = {}
	for key, entry in pairs(C.spec) do out[key] = entry.default end
	return out
end

-- The value table SuperBLT reads when it builds the options menu. MenuHelper looks
-- each item up as `data_table[item.value]`, where the item's "value" field is the
-- KEY name -- so the keys here are setting ids, matching menu/options.json.
--
-- Two reasons this is a live view rather than a copy:
--
--   * a multiple_choice exchanges 1-based indices while an enum is stored as its
--     name, so enums are converted on the way out. Which settings those are is read
--     from the spec, never restated, so a new enum cannot be left behind;
--   * MenuHelper reads the table inside a deferred hook closure, not at the call
--     that hands it over, so a snapshot can be read back after the values have
--     moved on. __index resolves against C.values at the moment BLT actually asks.
function C.menu_view()
	return setmetatable({}, {
		__index = function(_, key)
			local entry = C.spec[key]
			if not entry then return nil end
			if entry.kind == "enum" then
				return U.index_of(entry.values, C.values[key]) or 1
			end
			return C.values[key]
		end,
	})
end

function C.reset()
	C.values = C.defaults()
	EPA.log:set_level(C.values.log_level)
	C.apply_preset(C.values.preset)
	return C.values
end

--============================================================================
-- Persistence
--============================================================================
-- Minimal JSON for a flat table of scalars. That is the whole shape the settings
-- ever take, so a general parser would be a dependency bought for nothing.

local function encode(values)
	local parts = {}
	for _, key in ipairs(U.keys_sorted(values)) do
		local v = values[key]
		local encoded
		if type(v) == "boolean" then
			encoded = v and "true" or "false"
		elseif type(v) == "number" then
			encoded = string.format("%.6g", v)
		else
			encoded = '"' .. tostring(v):gsub('[\\"]', "") .. '"'
		end
		parts[#parts + 1] = string.format('"%s":%s', key, encoded)
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

-- Returns a key -> scalar map, or nil when the text is not a flat JSON object.
local function decode(text)
	if type(text) ~= "string" then return nil end
	local body = text:match("^%s*{(.*)}%s*$")
	if not body then return nil end

	local out = {}
	for key, raw in body:gmatch('"([%w_]+)"%s*:%s*([^,]+)') do
		raw = raw:match("^%s*(.-)%s*$")
		local value
		if raw == "true" then
			value = true
		elseif raw == "false" then
			value = false
		elseif raw:sub(1, 1) == '"' then
			value = raw:match('^"(.-)"$')
		else
			value = tonumber(raw)
		end
		if value ~= nil then out[key] = value end
	end
	return out
end

function C.save()
	if not next(C.values) then C.reset() end
	local path = C.save_file()
	local fh = io.open(path, "w")
	if not fh then
		EPA.log:alert("could not open '%s' for writing -- settings will NOT persist", tostring(path))
		return false
	end

	local ok = pcall(function() fh:write(encode(C.values)) end)
	fh:close()
	if not ok then
		EPA.log:alert("could not write '%s' -- settings will NOT persist", tostring(path))
		return false
	end
	return true
end

-- Read the settings file over the defaults. Returns true only when the file was
-- present and parsed; a missing or corrupt file leaves a fully valid default set,
-- because settings are never worth taking the mod down for.
function C.load()
	C.reset()

	local fh = io.open(C.save_file(), "r")
	if not fh then return false end
	local text = fh:read("*a")
	fh:close()

	local parsed = decode(text)
	if not parsed then
		EPA.log:warn("settings file was unreadable; defaults kept")
		return false
	end

	-- Preset first, so an explicitly stored tunable wins over the preset's value.
	if parsed.preset then C.set("preset", parsed.preset) end
	if C.PRESETS[C.values.preset] then C.apply_preset(C.values.preset) end

	for key, value in pairs(parsed) do
		if key ~= "preset" then C.set(key, value, true) end
	end
	if parsed.preset then C.values.preset = C.get("preset") end

	return true
end

return C
