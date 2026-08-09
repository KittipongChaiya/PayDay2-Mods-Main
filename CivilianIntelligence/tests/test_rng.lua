-- Civilian Intelligence :: seeded random source
--
-- Civilians have to differ from one another -- that is the whole point of the mod --
-- but the variation cannot come from math.random. PAYDAY 2 shares ONE global Lua
-- generator, so drawing from it shifts the sequence the game itself consumes and
-- would quietly perturb vanilla behaviour. It would also make the mod
-- irreproducible, which makes a bug report unusable.
--
-- So the mod owns its generator, seeded once per heist. These tests pin down the
-- three properties the rest of the mod depends on: determinism, stream
-- independence, and the fact that a certainty never consumes a draw.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("core/rng.lua")
local R = CI.rng

--============================================================================
-- the generator itself
--============================================================================

T.test("an unseeded generator still produces usable numbers", function()
	-- Nothing may depend on seeding having happened: a civilian can be appraised
	-- before the level id is known.
	R:reset()
	local v = R:next()
	T.between(v, 0, 1, "next() is in [0, 1)")
	T.falsy(R.seeded, "and the generator still knows it is unseeded")
end)

T.test("next stays strictly inside [0, 1) across a long run", function()
	R:seed(12345)
	local lo, hi = 1, 0
	for _ = 1, 5000 do
		local v = R:next()
		T.between(v, 0, 1, "every draw is in range")
		if v < lo then lo = v end
		if v > hi then hi = v end
	end
	T.lt(hi, 1, "never reaches 1")
	T.lt(lo, 0.01, "and the low end is actually exercised")
end)

T.test("the same seed replays the same sequence", function()
	R:seed(9001)
	local first = {}
	for i = 1, 20 do first[i] = R:next() end

	R:seed(9001)
	for i = 1, 20 do
		T.eq(R:next(), first[i], "draw " .. i .. " replays identically")
	end
end)

T.test("different seeds diverge immediately", function()
	R:seed(1)
	local a = R:next()
	R:seed(2)
	T.neq(R:next(), a, "adjacent seeds must not produce the same first draw")
end)

T.test("seed_from folds any value into a valid seed", function()
	T.truthy(R:seed_from("branchbank") > 0, "a level id seeds")
	local a = R:next()
	T.truthy(R:seed_from("branchbank_deluxe") > 0, "a similar level id seeds")
	T.neq(R:next(), a, "and lands somewhere else")

	T.truthy(R:seed_from(nil) > 0, "an unknown heist still gets a reproducible generator")
end)

--============================================================================
-- substreams -- the property the whole persona layer rests on
--============================================================================

T.test("a stream is stable: the same name always returns the same generator", function()
	R:seed(77)
	local s1 = R:stream("civ_A")
	local s2 = R:stream("civ_A")
	T.eq(s1, s2, "the stream is memoised, so a civilian keeps one persona all heist")
end)

T.test("drawing from one civilian's stream never advances another's", function()
	R:seed(77)
	local a = R:stream("civ_A")
	local b = R:stream("civ_B")

	local b_expected = {}
	for i = 1, 5 do b_expected[i] = b:next() end

	-- Re-seed and interleave heavy traffic on A before reading B.
	R:seed(77)
	local a2 = R:stream("civ_A")
	local b2 = R:stream("civ_B")
	for _ = 1, 500 do a2:next() end

	for i = 1, 5 do
		T.eq(b2:next(), b_expected[i],
			"civ_B draw " .. i .. " is unchanged by civ_A's traffic")
	end
	T.truthy(a ~= nil and a2 ~= nil, "both A streams exist")
end)

T.test("two different civilians get different streams", function()
	R:seed(77)
	T.neq(R:stream("civ_A"):next(), R:stream("civ_B"):next(),
		"distinct names must not collide on their first draw")
end)

T.test("reseeding drops every stream so personas are re-derived", function()
	R:seed(77)
	R:stream("civ_A")
	R:stream("civ_B")
	T.eq(R:stream_count(), 2, "two streams are held")
	R:seed(78)
	T.eq(R:stream_count(), 0, "a reseed clears them -- a new heist means new personas")
end)

T.test("forget drops one stream, for a civilian that left the world", function()
	R:seed(77)
	R:stream("civ_A")
	R:stream("civ_B")
	R:forget("civ_A")
	T.eq(R:stream_count(), 1, "only the named stream is dropped")
end)

--============================================================================
-- the draw API
--============================================================================

T.test("range stays inside its interval and tolerates a reversed one", function()
	R:seed(5)
	for _ = 1, 200 do T.between(R:range(2, 5), 2, 5, "range stays in [lo, hi]") end
	T.eq(R:range(5, 5), 5, "an empty interval yields lo rather than raising")
	T.eq(R:range(9, 3), 9, "a reversed interval yields lo -- a mis-set option degrades")
end)

T.test("int covers both bounds inclusively", function()
	R:seed(5)
	local seen = {}
	for _ = 1, 400 do seen[R:int(1, 3)] = true end
	T.truthy(seen[1] and seen[2] and seen[3], "all three values occur")
	T.falsy(seen[0] or seen[4], "and nothing outside the range does")
	T.eq(R:int(7, 7), 7, "a degenerate range yields the single value")
end)

T.test("a certainty consumes no draw, so enabling a feature cannot reroll the rest", function()
	R:seed(5)
	local baseline = {}
	for i = 1, 5 do baseline[i] = R:next() end

	R:seed(5)
	T.falsy(R:chance(0), "chance(0) is always false")
	T.falsy(R:chance(-1), "an out-of-range probability saturates rather than erroring")
	T.truthy(R:chance(1), "chance(1) is always true")
	T.truthy(R:chance(2), "and saturates at the top too")
	T.eq(R:jitter(10, 0), 10, "a zero radius is the identity")
	T.eq(R:jitter(10, nil), 10, "an absent radius is the identity")

	for i = 1, 5 do
		T.eq(R:next(), baseline[i], "draw " .. i .. " is where it would have been")
	end
end)

T.test("chance is roughly fair over many draws", function()
	R:seed(5)
	local hits = 0
	for _ = 1, 4000 do if R:chance(0.25) then hits = hits + 1 end end
	T.between(hits / 4000, 0.21, 0.29, "a quarter chance lands near a quarter")
end)

T.test("jitter stays inside its radius", function()
	R:seed(5)
	for _ = 1, 300 do T.between(R:jitter(100, 7), 93, 107, "jitter respects the radius") end
end)

T.test("jitter is symmetric, so a spread never shifts the mean", function()
	-- Lever 4 (evacuation timing) relies on this: an asymmetric spread would change
	-- how long civilians stay available as hostages, which is a balance change.
	R:seed(5)
	local sum = 0
	for _ = 1, 20000 do sum = sum + R:jitter(0, 1) end
	T.between(sum / 20000, -0.03, 0.03, "the mean displacement is ~0")
end)
