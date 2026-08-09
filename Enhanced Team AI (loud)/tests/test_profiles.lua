-- core/profiles.lua -- named tuning presets layered on top of the schema.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	local C = mock.load("core/config.lua")
	local P = mock.load("core/profiles.lua")
	return P, C
end

T.test("every profile named in the config enum actually exists", function()
	local P, C = fresh()
	for _, name in ipairs(C.SCHEMA.profile.values) do
		T.truthy(P.PROFILES[name], "profile '" .. name .. "' is offered but not defined")
	end
end)

T.test("every profile exists in the config enum", function()
	local P, C = fresh()
	for name in pairs(P.PROFILES) do
		local found = false
		for _, v in ipairs(C.SCHEMA.profile.values) do if v == name then found = true end end
		T.truthy(found, "profile '" .. name .. "' is defined but cannot be selected")
	end
end)

T.test("a profile only overrides keys that exist in the schema", function()
	local P, C = fresh()
	for name, overrides in pairs(P.PROFILES) do
		for key in pairs(overrides) do
			T.truthy(C.SCHEMA[key], name .. " overrides unknown key '" .. key .. "'")
		end
	end
end)

T.test("a profile never sets a value the schema would refuse", function()
	local P, C = fresh()
	for name, overrides in pairs(P.PROFILES) do
		for key, value in pairs(overrides) do
			T.ne(C:_coerce(key, value), nil, name .. "." .. key .. " is not a legal value")
			local spec = C.SCHEMA[key]
			if spec.type == "number" then
				T.eq(C:_coerce(key, value), value, name .. "." .. key .. " would be clamped, so the profile lies")
			end
		end
	end
end)

T.test("no profile touches the profile key itself", function()
	local P = fresh()
	for name, overrides in pairs(P.PROFILES) do
		T.eq(overrides.profile, nil, name .. " sets 'profile', which would recurse")
	end
end)

T.test("applying a profile writes its overrides into the config", function()
	local P, C = fresh()
	P.apply("tactical", C)
	for key, value in pairs(P.PROFILES.tactical) do
		T.eq(C:get(key), value, key .. " was not applied")
	end
end)

T.test("applying a profile records which profile is active", function()
	local P, C = fresh()
	P.apply("tactical", C)
	T.eq(C:get("profile"), "tactical")
end)

T.test("applying an unknown profile changes nothing", function()
	local P, C = fresh()
	local before = C:get("focus_concentration")
	T.falsy(P.apply("godmode", C), "an unknown profile is refused")
	T.eq(C:get("focus_concentration"), before)
end)

T.test("switching profiles does not leave the previous one's values behind", function()
	local P, C = fresh()
	P.apply("tactical", C)
	P.apply("vanilla_plus", C)
	for key, value in pairs(P.PROFILES.vanilla_plus) do
		T.eq(C:get(key), value, key .. " kept a stale value from the previous profile")
	end
	-- Keys the new profile does not mention must be back at their schema default,
	-- not left holding the old profile's number.
	for key in pairs(P.PROFILES.tactical) do
		if P.PROFILES.vanilla_plus[key] == nil then
			T.eq(C:get(key), C.SCHEMA[key].default, key .. " was not reset when the profile changed")
		end
	end
end)

T.test("vanilla_plus is the most conservative profile", function()
	local P, C = fresh()
	-- The point of the profile is restraint: it must not concentrate fire harder
	-- than the middle setting, or the name is a lie.
	P.apply("vanilla_plus", C)
	local conservative = C:get("focus_concentration")
	P.apply("tactical", C)
	local aggressive = C:get("focus_concentration")
	T.lt(conservative, aggressive)
end)

T.test("list returns the profiles in a stable order", function()
	local P = fresh()
	T.eq(table.concat(P.list(), ","), table.concat(P.list(), ","))
end)
