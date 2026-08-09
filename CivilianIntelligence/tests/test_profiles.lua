-- Civilian Intelligence :: behaviour profiles
--
-- A profile is a coherent starting point, not a lock: it writes a set of values
-- through config.set (so every one is validated and clamped) and then gets out of
-- the way, leaving each knob individually overridable.
--
-- The ordering assertions at the bottom are the interesting ones. A profile system
-- whose "conservative" preset is not actually more conservative than its
-- "cinematic" one is worse than no profiles at all, because it lies to the player.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("config/profiles.lua")
local C, P = CI.config, CI.profiles

T.test("the three profiles exist and map to the profile setting's range", function()
	local spec = C.SPEC.profile
	for index = spec.min, spec.max do
		T.truthy(type(P.name_of(index)) == "string",
			"profile index " .. index .. " must name a profile")
	end
	T.eq(P.name_of(spec.min), "vanilla_plus", "the lowest index is the most conservative preset")
end)

T.test("names and indices round-trip", function()
	for index = C.SPEC.profile.min, C.SPEC.profile.max do
		local name = P.name_of(index)
		T.eq(P.index_of(name), index, "'" .. name .. "' round-trips through its index")
	end
end)

T.test("an unknown profile is refused rather than guessed at", function()
	T.eq(P.name_of(99), nil, "an out-of-range index names nothing")
	T.eq(P.name_of(nil), nil, "a nil index names nothing")
	T.eq(P.index_of("not_a_profile"), nil, "an unknown name has no index")
	T.falsy(P.apply("not_a_profile"), "applying an unknown profile does nothing")
	T.falsy(P.apply(nil), "applying nil does nothing")
end)

T.test("every value in every profile is accepted by the spec", function()
	-- A profile that had to be clamped on the way in would silently differ from what
	-- it documents, which is exactly the kind of drift this catches.
	for name, overrides in pairs(P.VALUES) do
		for key, v in pairs(overrides) do
			local spec = C.SPEC[key]
			T.neq(spec, nil, name .. " sets unknown key '" .. key .. "'")
			if spec.type == "number" then
				T.between(v, spec.min, spec.max,
					name .. "." .. key .. " is outside the spec range and would be clamped")
			else
				T.eq(type(v), "boolean", name .. "." .. key .. " must be a boolean")
			end
		end
	end
end)

T.test("a profile never overrides the player's own switches", function()
	-- Choosing a behaviour preset must not turn the mod off, turn logging on, or
	-- recursively set the profile.
	for name, overrides in pairs(P.VALUES) do
		T.eq(overrides.enabled, nil, name .. " must not touch 'enabled'")
		T.eq(overrides.log_level, nil, name .. " must not touch 'log_level'")
		T.eq(overrides.profile, nil, name .. " must not set 'profile'")
	end
end)

T.test("every profile sets every behavioural knob", function()
	-- A partial profile would be a real bug rather than a convenience: applying
	-- cinematic and then vanilla_plus would leave whichever knobs vanilla_plus
	-- happened not to mention sitting at cinematic's values.
	for name, overrides in pairs(P.VALUES) do
		for _, key in ipairs(P.BEHAVIOURAL) do
			T.neq(overrides[key], nil, name .. " does not set behavioural knob '" .. key .. "'")
		end
	end
end)

T.test("switching profiles leaves nothing behind from the previous one", function()
	C.reset()
	P.apply("cinematic")
	P.apply("vanilla_plus")
	local after_switch = C.snapshot()

	C.reset()
	P.apply("vanilla_plus")
	local direct = C.snapshot()

	for _, key in ipairs(P.BEHAVIOURAL) do
		T.eq(after_switch[key], direct[key],
			key .. " still carries the previous profile's value")
	end
	C.reset()
end)

T.test("applying a profile writes its values and leaves the switches alone", function()
	C.reset()
	C.set("enabled", false)
	C.set("log_level", 3)

	local applied = P.apply("cinematic")
	T.gt(applied, 0, "something was applied")
	for key, v in pairs(P.VALUES.cinematic) do
		T.near(type(v) == "number" and C.get(key) or 0, type(v) == "number" and v or 0, 1e-9,
			"cinematic." .. key .. " reached the settings")
	end
	T.eq(C.get("enabled"), false, "the master switch is untouched")
	T.eq(C.get("log_level"), 3, "and so is the log level")
	C.reset()
end)

T.test("a profile can be applied by index as well as by name", function()
	C.reset()
	local by_index = P.apply(P.index_of("cinematic"))
	local snapshot_index = C.snapshot()
	C.reset()
	local by_name = P.apply("cinematic")
	local snapshot_name = C.snapshot()

	T.eq(by_index, by_name, "both forms apply the same number of values")
	for key in pairs(C.SPEC) do
		T.eq(snapshot_index[key], snapshot_name[key], key .. " matches between the two forms")
	end
	C.reset()
end)

T.test("individual knobs stay overridable after a profile is applied", function()
	C.reset()
	P.apply("cinematic")
	T.truthy(C.set("variation", 0.1), "a knob can still be written")
	T.near(C.get("variation"), 0.1, 1e-9, "and the write sticks")
	C.reset()
end)

--============================================================================
-- the profiles actually mean what they claim
--============================================================================

local function value_under(name, key)
	C.reset()
	P.apply(name)
	return C.get(key)
end

T.test("vanilla_plus really is the most conservative preset", function()
	-- It exists for players who want the variance without the balance drift, so it
	-- must hesitate least and vary least of the three.
	for _, key in ipairs({ "report_delay_max_s", "react_delay_max_s", "variation", "compliance_spread" }) do
		local vp = value_under("vanilla_plus", key)
		local re = value_under("realistic", key)
		local ci = value_under("cinematic", key)
		T.lte(vp, re, "vanilla_plus." .. key .. " must not exceed realistic")
		T.lte(re, ci, "realistic." .. key .. " must not exceed cinematic")
	end
	C.reset()
end)

T.test("the default settings are the realistic profile", function()
	-- Otherwise a fresh install shows a profile in the menu that does not describe
	-- the behaviour the player is actually getting.
	C.reset()
	local defaults = C.snapshot()
	T.eq(P.name_of(defaults.profile), "realistic", "the default profile index names 'realistic'")

	P.apply("realistic")
	for key in pairs(C.SPEC) do
		if key ~= "profile" then
			T.eq(C.get(key), defaults[key], key .. " differs between defaults and the realistic profile")
		end
	end
	C.reset()
end)
