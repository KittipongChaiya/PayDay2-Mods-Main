-- Stacker And Collector :: settings
--
-- One SPEC table drives everything: the defaults, the type and range validation,
-- the set of keys accepted from the settings file, and the mod options page. A
-- new setting is one entry here plus one item in menu/options.json.
--
-- Settings that change what the patch produces re-run it immediately (through
-- patch:reconfigure, which restores the vanilla values first), so changing the
-- cap mid-session takes effect without a restart.

local SNC = _G.StackerAndCollector
local Log = SNC.log

SNC.config = SNC.config or {}
local Config = SNC.config

-- `patches` marks a setting the tweak-data output depends on.
Config.SPEC = {
	enabled = {
		default = true
	},
	stack_cap = {
		default = 100,
		min = 2,
		max = 9999,
		patches = true
	},
	unblock_repeat_pickups = {
		default = true,
		patches = true
	},
	respect_pickup_groups = {
		default = true,
		patches = true
	},
	include_cable_ties = {
		default = false,
		patches = true
	},
	transfer_full_stack = {
		default = false,
		patches = true
	},
	log_level = {
		default = 0,
		min = 0,
		max = 4
	}
}

Config.settings = Config.settings or {}

for key, spec in pairs(Config.SPEC) do
	if Config.settings[key] == nil then
		Config.settings[key] = spec.default
	end
end

function Config:get(key)
	local value = self.settings[key]

	if value == nil then
		local spec = self.SPEC[key]

		return spec and spec.default
	end

	return value
end

-- Coerce `value` to the type of the setting's default and clamp it into range.
-- Returns nil for an unknown key or a value that cannot be made sense of, which
-- is how both the settings file and the menu reject junk.
function Config:sanitize(key, value)
	local spec = self.SPEC[key]

	if not spec then
		return nil
	end

	if type(spec.default) == "boolean" then
		if type(value) == "boolean" then
			return value
		end

		return nil
	end

	local number = tonumber(value)

	if not number then
		return nil
	end

	number = math.floor(number)

	if spec.min then
		number = math.max(spec.min, number)
	end

	if spec.max then
		number = math.min(spec.max, number)
	end

	return number
end

function Config:set(key, value)
	local clean = self:sanitize(key, value)

	if clean == nil or clean == self.settings[key] then
		return false
	end

	self.settings[key] = clean

	if key == "log_level" then
		Log:set_level(clean)
	end

	local spec = self.SPEC[key]

	-- patch.lua loads after this module, so guard the call rather than assume
	-- load order -- a setting written during boot must not be able to fail here.
	if (spec.patches or key == "enabled") and SNC.patch then
		SNC.patch:reconfigure()
	end

	Log:debug("setting %s = %s", key, tostring(clean))
	self:save()

	return true
end

local function settings_path()
	return (rawget(_G, "SavePath") or "") .. "stacker_and_collector.txt"
end

-- Settings are stored as a Lua literal the game can load back with loadstring:
-- no JSON dependency, and only scalars are ever written.
local function serialize(settings)
	local parts = {
		"return {"
	}

	for key in pairs(Config.SPEC) do
		local value = settings[key]

		if type(value) == "boolean" or type(value) == "number" then
			parts[#parts + 1] = string.format("\t[%q] = %s,", key, tostring(value))
		end
	end

	parts[#parts + 1] = "}"

	return table.concat(parts, "\n")
end

function Config:save()
	local ok, err = pcall(function()
		local file = io.open(settings_path(), "w")

		if not file then
			return
		end

		file:write(serialize(self.settings))
		file:close()
	end)

	if not ok then
		Log:warn("could not save settings: %s", tostring(err))
	end
end

function Config:load()
	local ok, err = pcall(function()
		local file = io.open(settings_path(), "r")

		if not file then
			return
		end

		local content = file:read("*a")

		file:close()

		if not content or content == "" then
			return
		end

		local chunk = loadstring(content)

		if not chunk then
			return
		end

		local parsed, data = pcall(chunk)

		if not parsed or type(data) ~= "table" then
			return
		end

		-- Only known keys, only after sanitizing: a hand-edited or corrupted
		-- settings file can never push an out-of-range cap into the patch.
		for key in pairs(self.SPEC) do
			local clean = self:sanitize(key, data[key])

			if clean ~= nil then
				self.settings[key] = clean
			end
		end
	end)

	if not ok then
		Log:warn("could not load settings: %s", tostring(err))
	end

	Log:set_level(self:get("log_level"))
end
