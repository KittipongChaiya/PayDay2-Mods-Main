-- Civilian Intelligence :: civilian personality
--
-- A persona is the small bundle of numbers that makes one civilian behave slightly
-- unlike another -- how much they take before panicking, how readily they obey a
-- shout, how much a neighbour's fear moves them. It is not a personality system and
-- it holds no opinions; it is the variation that stops a room of civilians reacting
-- as one organism.
--
-- Two properties carry real weight beyond "they differ":
--   * the distribution is UNBIASED. Every trait averages to zero across civilians,
--     so the mod widens the spread of behaviour without shifting its centre away
--     from vanilla. Lever 4 in particular depends on this.
--   * `variation` reaches ZERO. At 0 every civilian is identical, which is the
--     closest the mod gets to vanilla while still running. A dial that cannot reach
--     off is a switch with extra steps.
--
-- Pure apart from reading the mod's own generator: no engine, no globals.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("core/rng.lua")
mock.load("mind/persona.lua")
local P, R = CI.persona, CI.rng

--============================================================================
-- shape
--============================================================================

T.test("a neutral persona is all zeros", function()
	local n = P.neutral()
	for _, trait in ipairs(P.TRAITS) do
		T.eq(n[trait], 0, trait .. " must be neutral")
	end
end)

T.test("the traits the rest of the mod reads all exist", function()
	local declared = {}
	for _, t in ipairs(P.TRAITS) do declared[t] = true end
	for _, t in ipairs({ "nerve", "compliance", "initiative", "sociability", "resolve" }) do
		T.truthy(declared[t], "TRAITS is missing '" .. t .. "'")
	end
end)

T.test("a built persona carries every trait, so consumers need no nil checks", function()
	R:seed(1)
	local p = P.build(R:stream("civ_1"), 1.0)
	for _, trait in ipairs(P.TRAITS) do
		T.eq(type(p[trait]), "number", trait .. " must be a number")
	end
end)

--============================================================================
-- the variation dial
--============================================================================

T.test("at zero variation every civilian is identical and neutral", function()
	R:seed(1)
	local a = P.build(R:stream("civ_A"), 0)
	local b = P.build(R:stream("civ_B"), 0)
	for _, trait in ipairs(P.TRAITS) do
		T.eq(a[trait], 0, trait .. " is neutral at variation 0")
		T.eq(b[trait], a[trait], trait .. " is the same for every civilian")
	end
end)

T.test("traits stay inside [-1, 1] at every variation", function()
	for _, v in ipairs({ 0, 0.25, 0.5, 1 }) do
		R:seed(42)
		for i = 1, 200 do
			local p = P.build(R:stream("civ_" .. i), v)
			for _, trait in ipairs(P.TRAITS) do
				T.between(p[trait], -1, 1, trait .. " out of range at variation " .. v)
			end
		end
	end
end)

T.test("variation scales the traits without reshuffling who is who", function()
	-- Each trait is drawn at full strength and then scaled, rather than drawn from a
	-- narrowed range. That keeps the RELATIVE differences between civilians constant
	-- as the dial moves: turning variation down makes everyone blander, not
	-- different people.
	R:seed(7)
	local full = P.build(R:stream("civ_X"), 1.0)
	R:seed(7)
	local half = P.build(R:stream("civ_X"), 0.5)
	for _, trait in ipairs(P.TRAITS) do
		T.near(half[trait], full[trait] * 0.5, 1e-9, trait .. " must scale linearly")
	end
end)

T.test("an unusable variation is treated as neutral rather than trusted", function()
	R:seed(7)
	for _, bad in ipairs({ -1, 5, 0 / 0, math.huge }) do
		local p = P.build(R:stream("civ_Y"), bad)
		for _, trait in ipairs(P.TRAITS) do
			T.between(p[trait], -1, 1, trait .. " stays in range for variation " .. tostring(bad))
		end
	end
end)

T.test("a missing generator yields a neutral persona instead of raising", function()
	local p = P.build(nil, 1.0)
	for _, trait in ipairs(P.TRAITS) do
		T.eq(p[trait], 0, trait .. " falls back to neutral")
	end
end)

--============================================================================
-- fairness: the distribution must not be biased
--============================================================================

T.test("every trait averages to zero across a crowd", function()
	-- A biased distribution would shift the AVERAGE civilian away from vanilla,
	-- which is a balance change wearing a personality costume.
	R:seed(31337)
	local sums, n = {}, 3000
	for _, trait in ipairs(P.TRAITS) do sums[trait] = 0 end
	for i = 1, n do
		local p = P.build(R:stream("civ_" .. i), 1.0)
		for _, trait in ipairs(P.TRAITS) do sums[trait] = sums[trait] + p[trait] end
	end
	for _, trait in ipairs(P.TRAITS) do
		T.between(sums[trait] / n, -0.05, 0.05, trait .. " is biased away from neutral")
	end
end)

T.test("the crowd actually varies -- the traits are not all the same value", function()
	R:seed(99)
	local lo, hi = math.huge, -math.huge
	for i = 1, 500 do
		local v = P.build(R:stream("civ_" .. i), 1.0).nerve
		lo, hi = math.min(lo, v), math.max(hi, v)
	end
	T.lt(lo, -0.4, "some civilians are well below neutral")
	T.gt(hi, 0.4, "and some well above")
end)

T.test("traits are independent -- a nervy civilian is not automatically defiant", function()
	R:seed(1234)
	local matches = 0
	for i = 1, 500 do
		local p = P.build(R:stream("civ_" .. i), 1.0)
		if (p.nerve >= 0) == (p.compliance >= 0) then matches = matches + 1 end
	end
	T.between(matches / 500, 0.4, 0.6, "two traits agree about half the time, as independent ones should")
end)

--============================================================================
-- caching by civilian
--============================================================================

T.test("a civilian keeps one persona for the whole heist", function()
	R:seed(5)
	P.reset()
	local a = P.for_key("u_17", 1.0)
	local b = P.for_key("u_17", 1.0)
	T.eq(a, b, "the same key returns the very same persona")
end)

T.test("two civilians get different personas", function()
	R:seed(5)
	P.reset()
	local a = P.for_key("u_17", 1.0)
	local b = P.for_key("u_18", 1.0)
	local same = true
	for _, trait in ipairs(P.TRAITS) do
		if a[trait] ~= b[trait] then same = false end
	end
	T.falsy(same, "two civilians must not share a personality")
end)

T.test("changing the variation dial re-derives every persona", function()
	R:seed(5)
	P.reset()
	local before = P.for_key("u_17", 1.0)
	local after = P.for_key("u_17", 0.5)
	T.near(after.nerve, before.nerve * 0.5, 1e-9, "the cache followed the dial")
end)

T.test("the cache can be bounded and cleared", function()
	R:seed(5)
	P.reset()
	T.eq(P.count(), 0, "a reset cache is empty")
	P.for_key("u_1", 1.0)
	P.for_key("u_2", 1.0)
	T.eq(P.count(), 2, "two civilians are held")
	P.forget("u_1")
	T.eq(P.count(), 1, "one can be dropped when its civilian leaves the world")
	P.reset()
	T.eq(P.count(), 0, "and the whole cache goes at heist end")
end)

T.test("a persona survives being asked for with an odd key", function()
	P.reset()
	for _, key in ipairs({ 12, "", "u_1" }) do
		local p = P.for_key(key, 1.0)
		T.eq(type(p), "table", "a persona is always returned for key " .. tostring(key))
	end
	local p = P.for_key(nil, 1.0)
	T.eq(type(p), "table", "even for a nil key")
end)
