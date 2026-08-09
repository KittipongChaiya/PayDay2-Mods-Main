-- Enhanced Team AI (loud) :: behaviour profiles
--
-- A profile is a named set of overrides on the tuning keys -- nothing more. It
-- deliberately cannot switch behaviours on or off: those are the player's
-- per-behaviour toggles, and a preset silently disabling one would be a nasty
-- surprise.
--
-- `balanced` is empty on purpose: it IS the schema's defaults, so the defaults
-- stay the single source of truth rather than being duplicated here.

local ETAL = _G.EnhancedTeamAILoud
local L = ETAL.log

local P = {}

P.PROFILES = {
	-- Restraint. Closest to how vanilla bots behave, with the rough edges off.
	vanilla_plus = {
		focus_concentration = 0.25,
		focus_switch_cooldown = 1.2,
		threat_horizon = 1800,
		protect_radius = 700,
		max_threats = 16,
	},

	-- The default. Its values live in the schema.
	balanced = {},

	-- Tighter coordination: the crew converges harder and looks further out.
	tactical = {
		focus_concentration = 0.85,
		focus_switch_cooldown = 0.5,
		threat_horizon = 3200,
		protect_radius = 1100,
		max_threats = 32,
	},
}

-- The union of every key any profile touches. Switching profiles resets these
-- to their schema default first, so the previous profile leaves nothing behind.
local function managed_keys()
	local seen, out = {}, {}
	for _, overrides in pairs(P.PROFILES) do
		for key in pairs(overrides) do
			if not seen[key] then
				seen[key] = true
				out[#out + 1] = key
			end
		end
	end
	table.sort(out)
	return out
end

function P.list()
	local out = {}
	for name in pairs(P.PROFILES) do out[#out + 1] = name end
	table.sort(out)
	return out
end

function P.apply(name, config)
	local overrides = P.PROFILES[name]
	if not overrides then
		if L then L:warn(L.SUB.config, "unknown profile '%s'", tostring(name)) end
		return false
	end

	for _, key in ipairs(managed_keys()) do
		if overrides[key] == nil then
			config:set(key, config.SCHEMA[key].default)
		end
	end
	for key, value in pairs(overrides) do
		config:set(key, value)
	end

	config:set("profile", name)
	if L then L:info(L.SUB.config, "applied profile '%s'", name) end
	return true
end

if ETAL then ETAL.profiles = P end

return P
