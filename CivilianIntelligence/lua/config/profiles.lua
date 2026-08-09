-- Civilian Intelligence :: behaviour profiles
--
-- A profile is a coherent set of tuning values under a name a player can reason
-- about, applied through config.set so every value is still validated and clamped.
-- It is a starting point, not a lock: after applying one, every knob remains
-- individually overridable.
--
-- COMPLETENESS. Every profile sets every behavioural knob. A partial profile would
-- be a bug rather than a shortcut -- applying `cinematic` and then `vanilla_plus`
-- would leave whichever values `vanilla_plus` did not mention sitting at
-- `cinematic`'s. The suite enforces this.
--
-- WHAT A PROFILE MAY NOT TOUCH. `enabled`, `log_level` and `profile` itself are the
-- player's own switches, not behaviour. Choosing a preset must never turn the mod
-- off, start writing to the log, or recurse.
--
-- Pure Lua apart from writing through config: no engine dependency.

local CI = _G.CivilianIntelligence
local C = CI.config

local P = {}
CI.profiles = P

-- Ordered to match the `profile` setting's range: index 0 is the most conservative
-- preset and index 2 the strongest, so the slider reads as an intensity.
P.NAMES = { [0] = "vanilla_plus", [1] = "realistic", [2] = "cinematic" }

-- The knobs a profile is allowed to set: every SPEC key except the player's own
-- switches. Derived rather than listed, so a knob added to SPEC is automatically
-- covered -- and the completeness test immediately points at the profiles that have
-- not been given a value for it.
local RESERVED = { enabled = true, log_level = true, profile = true }

P.BEHAVIOURAL = (function()
	local keys = {}
	for key in pairs(C.SPEC) do
		if not RESERVED[key] then keys[#keys + 1] = key end
	end
	table.sort(keys) -- pairs() order is not stable; a profile listing must be
	return keys
end)()

-- `realistic` is the shipped default, so it is derived from the SPEC defaults rather
-- than restated. Restating them would create two sources of truth that drift.
local function from_defaults()
	local t = {}
	for _, key in ipairs(P.BEHAVIOURAL) do t[key] = C.SPEC[key].default end
	return t
end

-- Build a profile as an explicit set of deltas on the defaults, then fill in the
-- rest. This keeps each profile complete (see above) while letting its definition
-- show only what actually distinguishes it.
local function derive(deltas)
	local t = from_defaults()
	for key, v in pairs(deltas) do t[key] = v end
	return t
end

P.VALUES = {
	-- The variance without the balance drift. Hesitation is nearly absent, so
	-- time-to-alarm stays within a second of vanilla; what remains is that civilians
	-- differ from one another and remember what they saw.
	vanilla_plus = derive({
		react_delay_max_s    = 0.8,
		report_delay_max_s   = 1.0,
		variation            = 0.35,
		compliance_spread    = 0.15,
		max_shouts_to_comply = 1,
		evac_delay_spread_s  = 2.0,
		social_weight        = 0.30,
	}),

	-- The intended experience, and the shipped default.
	realistic = from_defaults(),

	-- Panic spreads harder and personality shows more. Civilians read as a crowd
	-- rather than a set of individuals, at the cost of a larger deviation from
	-- vanilla timing in both directions the mod is allowed to move.
	cinematic = derive({
		react_delay_max_s    = 3.5,
		report_delay_max_s   = 7.0,
		variation            = 1.0,
		compliance_spread    = 0.75,
		max_shouts_to_comply = 3,
		evac_delay_spread_s  = 7.0,
		social_weight        = 1.10,
		social_cap           = 2.0,
		gain_distress        = 0.55,
		half_life_s          = 40,
	}),
}

function P.name_of(index)
	if type(index) ~= "number" or index ~= index then return nil end
	return P.NAMES[math.floor(index)]
end

function P.index_of(name)
	for index, n in pairs(P.NAMES) do
		if n == name then return index end
	end
	return nil
end

-- Apply a profile by name or index. Returns the number of values written, or false
-- when the profile is unknown -- never a partial application of a guessed-at name.
function P.apply(which)
	local name = which
	if type(which) == "number" then name = P.name_of(which) end

	local overrides = type(name) == "string" and P.VALUES[name] or nil
	if not overrides then
		CI.log:debug("unknown profile '%s'; nothing applied", tostring(which))
		return false
	end

	local applied = 0
	for _, key in ipairs(P.BEHAVIOURAL) do
		local v = overrides[key]
		if v ~= nil and C.set(key, v) then applied = applied + 1 end
	end

	CI.log:info("applied profile '%s' (%d values)", name, applied)
	return applied
end

return P
