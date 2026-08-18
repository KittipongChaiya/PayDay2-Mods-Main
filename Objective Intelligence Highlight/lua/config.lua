-- Objective Intelligence Highlight :: configuration
--
-- Holds every user-facing setting, its default, and its validation rule. The mod
-- is fully functional on defaults alone, so a missing or corrupt settings file is
-- never fatal -- it simply means "everything is default".
--
-- Settings persist to a flat key/value file in the SuperBLT SavePath. A flat
-- format is used rather than JSON because SuperBLT's JSON helper is not
-- guaranteed to be loaded at the point the mod boots, and the schema here is one
-- level deep by design.
--
-- Colours are stored as three floats in 0..1 (`r,g,b`). They are kept as plain
-- Lua numbers here and only turned into engine Vector3/Color values by
-- present/palette.lua, which keeps this module pure and testable.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log

OIH.config = OIH.config or {}
local Config = OIH.config

local CATEGORY = C.CATEGORY

--============================================================================
-- schema
--============================================================================
-- Every setting declares its type and, where meaningful, its bounds. The schema
-- is the single source of truth: defaults, validation, persistence and the menu
-- coverage test all read it, so a new setting cannot be half-added.
--
-- type: "bool" | "number" | "color"
Config.SCHEMA = {
	-- master ---------------------------------------------------------------
	enabled = { type = "bool", default = true },

	-- what gets highlighted ------------------------------------------------
	highlight_collectibles = { type = "bool", default = true },
	highlight_objectives = { type = "bool", default = true },
	show_completed = { type = "bool", default = false },

	-- Two kinds of carryable the player already knows about, and which are noise
	-- rather than information. Both default off.
	--
	-- Bodies and hostages are carryables like any loot bag, so without this they
	-- would light up alongside the money. A bag a player has thrown down is one
	-- somebody has already found and moved; highlighting it says nothing new.
	highlight_body_bags = { type = "bool", default = false },
	highlight_dropped_bags = { type = "bool", default = false },

	-- Reveals targets the mission script has NOT yet exposed. Off by default,
	-- and deliberately phrased as a spoiler switch: with it on the mod will
	-- highlight objective steps the game has not legitimately shown yet.
	reveal_unexposed = { type = "bool", default = false },

	-- presentation ---------------------------------------------------------
	use_waypoint_fallback = { type = "bool", default = true },
	waypoint_limit = { type = "number", default = 6, min = 0, max = 32, step = 1 },
	preserve_selection_color = { type = "bool", default = true },

	-- colours --------------------------------------------------------------
	-- Two representations of the same thing, and the split is deliberate.
	--
	-- `palette_*` is what the options menu drives: an index into
	-- const.COLOR_PRESETS, because a slider over named colours is something the
	-- SuperBLT menu can express reliably.
	--
	-- `color_*` is the stored truth an outline is actually drawn with, and it can
	-- hold any RGB triple. Moving the menu slider rewrites it; hand-editing the
	-- settings file gives a colour the menu cannot name. `menu = false` marks it
	-- as file-only so the menu-coverage test does not demand an item for it.
	palette_collectible = { type = "number", default = 2, min = 1, max = 8, step = 1 },
	palette_primary = { type = "number", default = 1, min = 1, max = 8, step = 1 },
	palette_secondary = { type = "number", default = 3, min = 1, max = 8, step = 1 },
	palette_optional = { type = "number", default = 4, min = 1, max = 8, step = 1 },
	palette_escape = { type = "number", default = 5, min = 1, max = 8, step = 1 },
	palette_completed = { type = "number", default = 8, min = 1, max = 8, step = 1 },

	color_collectible = { type = "color", menu = false, default = { 0.15, 0.85, 1.0 } },
	color_primary = { type = "color", menu = false, default = { 1.0, 0.85, 0.1 } },
	color_secondary = { type = "color", menu = false, default = { 0.65, 0.35, 1.0 } },
	color_optional = { type = "color", menu = false, default = { 0.35, 1.0, 0.45 } },
	color_escape = { type = "color", menu = false, default = { 1.0, 0.35, 0.25 } },
	color_completed = { type = "color", menu = false, default = { 0.45, 0.45, 0.45 } },

	-- diagnostics ----------------------------------------------------------
	log_level = { type = "number", default = 2, min = 0, max = 5, step = 1 },
	debug_report = { type = "bool", default = false },
}

-- Category -> the setting holding its colour. Built from the schema so a new
-- category without a colour is caught by the test suite rather than at runtime.
Config.CATEGORY_COLOR_KEY = {}
Config.CATEGORY_PALETTE_KEY = {}
for _, category in ipairs(C.CATEGORY_ORDER) do
	Config.CATEGORY_COLOR_KEY[category] = "color_" .. category
	Config.CATEGORY_PALETTE_KEY[category] = "palette_" .. category
end

-- Category -> the toggle that governs it. Collectibles and objective-ish
-- categories are switched independently; `completed` has its own switch.
Config.CATEGORY_TOGGLE_KEY = {
	[CATEGORY.COLLECTIBLE] = "highlight_collectibles",
	[CATEGORY.PRIMARY] = "highlight_objectives",
	[CATEGORY.SECONDARY] = "highlight_objectives",
	[CATEGORY.OPTIONAL] = "highlight_objectives",
	[CATEGORY.ESCAPE] = "highlight_objectives",
	[CATEGORY.COMPLETED] = "show_completed",
}

--============================================================================
-- state
--============================================================================
Config._values = Config._values or {}
Config._listeners = Config._listeners or {}

local function clone_default(spec)
	if spec.type == "color" then
		return { spec.default[1], spec.default[2], spec.default[3] }
	end
	return spec.default
end

-- Reset every setting to its default. Also the initialiser: `_values` starts
-- empty and this fills it, so `get` never has to fall back.
-- `notify` defaults to true: a bulk reset changes as much as any single `set`,
-- and the controller re-applies highlights from a change notification. It is only
-- suppressed for the initial load, where there is nothing yet to notify.
function Config:reset(notify)
	self._values = {}
	for key, spec in pairs(self.SCHEMA) do
		self._values[key] = clone_default(spec)
	end
	Log:set_level(self._values.log_level)

	if notify ~= false then
		self:_notify("reset", nil)
	end
end

--============================================================================
-- validation
--============================================================================
local function clamp(n, spec)
	if spec.min and n < spec.min then n = spec.min end
	if spec.max and n > spec.max then n = spec.max end
	if spec.step == 1 then n = math.floor(n + 0.5) end
	return n
end

local function clamp01(n)
	if n < 0 then return 0 end
	if n > 1 then return 1 end
	return n
end

-- Coerce `value` into something valid for `key`, or return nil when it cannot be
-- salvaged. Every path into the settings table goes through here, so no
-- downstream module has to defend against a bad type.
function Config:coerce(key, value)
	local spec = self.SCHEMA[key]
	if not spec then return nil end

	if spec.type == "bool" then
		if type(value) == "boolean" then return value end
		if value == "on" or value == "true" or value == 1 then return true end
		if value == "off" or value == "false" or value == 0 then return false end
		return nil
	end

	if spec.type == "number" then
		local n = tonumber(value)
		if not n then return nil end
		return clamp(n, spec)
	end

	if spec.type == "color" then
		local r, g, b
		if type(value) == "table" then
			r, g, b = tonumber(value[1]), tonumber(value[2]), tonumber(value[3])
		elseif type(value) == "string" then
			r, g, b = value:match("^%s*([^,]+),([^,]+),([^,]+)%s*$")
			r, g, b = tonumber(r), tonumber(g), tonumber(b)
		end
		if not r or not g or not b then return nil end
		return { clamp01(r), clamp01(g), clamp01(b) }
	end

	return nil
end

--============================================================================
-- access
--============================================================================
function Config:get(key)
	local value = self._values[key]
	if value == nil then
		local spec = self.SCHEMA[key]
		return spec and clone_default(spec) or nil
	end
	return value
end

-- A colour as three numbers, for callers that do not want to index a table.
function Config:get_color(key)
	local c = self:get(key)
	if type(c) ~= "table" then return 1, 1, 1 end
	return c[1] or 1, c[2] or 1, c[3] or 1
end

-- Set a setting, validating first. Returns true when the stored value changed,
-- which is what the caller uses to decide whether a re-apply is needed. An
-- invalid value is rejected and logged rather than stored.
function Config:set(key, value)
	local coerced = self:coerce(key, value)
	if coerced == nil then
		Log:warn("rejected invalid value for '%s': %s", tostring(key), tostring(value))
		return false
	end

	local old = self._values[key]
	local changed
	if self.SCHEMA[key].type == "color" then
		changed = type(old) ~= "table"
			or old[1] ~= coerced[1] or old[2] ~= coerced[2] or old[3] ~= coerced[3]
	else
		changed = old ~= coerced
	end

	self._values[key] = coerced
	if key == "log_level" then Log:set_level(coerced) end
	if changed then self:_notify(key, coerced) end
	return changed
end

-- Register a callback fired whenever any setting changes. Used by the controller
-- to re-apply highlights immediately rather than waiting for the next event.
function Config:on_change(id, fn)
	self._listeners[id] = fn
end

function Config:_notify(key, value)
	for id, fn in pairs(self._listeners) do
		local ok, err = pcall(fn, key, value)
		if not ok then
			Log:error("config listener '%s' failed: %s", tostring(id), tostring(err))
		end
	end
end

--============================================================================
-- persistence
--============================================================================
function Config:path()
	return (rawget(_G, "SavePath") or "") .. "objective_intelligence_highlight.txt"
end

local function serialise(spec, value)
	if spec.type == "bool" then return value and "true" or "false" end
	if spec.type == "color" then
		return string.format("%.4f,%.4f,%.4f", value[1], value[2], value[3])
	end
	return tostring(value)
end

-- Persist to SavePath. Returns true on success; a write failure is a warning,
-- never an error the player has to act on -- the session still works.
function Config:save()
	local keys = {}
	for key in pairs(self.SCHEMA) do keys[#keys + 1] = key end
	table.sort(keys)

	local lines = { "# Objective Intelligence Highlight settings" }
	for _, key in ipairs(keys) do
		lines[#lines + 1] = key .. "=" .. serialise(self.SCHEMA[key], self:get(key))
	end

	local ok, err = pcall(function()
		local f = assert(io.open(self:path(), "w"))
		f:write(table.concat(lines, "\n"), "\n")
		f:close()
	end)
	if not ok then
		Log:warn("could not save settings: %s", tostring(err))
		return false
	end
	return true
end

-- Load from SavePath, layering over the defaults. Unknown keys and unparseable
-- lines are skipped with a debug note: a settings file written by a newer
-- version must not stop an older one from starting.
function Config:load()
	-- Silent: this is establishing the baseline, not changing a live setting. The
	-- per-key `set` calls below notify individually for anything the file changes.
	self:reset(false)

	local f = io.open(self:path(), "r")
	if not f then return false end

	local ok, err = pcall(function()
		for line in f:lines() do
			if line ~= "" and line:sub(1, 1) ~= "#" then
				local key, value = line:match("^([%w_]+)=(.*)$")
				if key and self.SCHEMA[key] then
					if not self:set(key, value) then
						-- Unchanged or rejected; either way nothing more to do.
						Log:trace("setting '%s' left at default", key)
					end
				elseif key then
					Log:debug("ignoring unknown setting '%s'", key)
				end
			end
		end
	end)
	f:close()

	if not ok then
		Log:warn("settings file unreadable, using defaults: %s", tostring(err))
		self:reset(false)
		return false
	end
	return true
end

-- Apply a named palette choice to a category, writing through to the colour the
-- outline is actually drawn with. The menu calls this; nothing else needs to.
-- Returns true when the resulting colour changed.
function Config:set_palette(category, index)
	local palette_key = self.CATEGORY_PALETTE_KEY[category]
	local color_key = self.CATEGORY_COLOR_KEY[category]
	if not palette_key or not color_key then return false end

	self:set(palette_key, index)
	return self:set(color_key, C.palette_rgb(self:get(palette_key)))
end

-- Initialise on first load only. Re-running this file (another mod re-entering
-- the bootstrap, a dev reload) must not throw away the player's live settings,
-- because nothing would call `load` again to put them back.
if next(Config._values) == nil then
	Config:reset(false)
end

return Config
