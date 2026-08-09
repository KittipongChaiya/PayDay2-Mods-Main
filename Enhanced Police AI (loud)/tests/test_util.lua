-- Enhanced Police AI :: guarded primitives
--
-- Every engine read in the mod goes through get()/call(), and every raw number
-- through num(). These tests pin the two failure modes that matter: an engine
-- accessor that is missing or throws must yield nil rather than propagate, and a
-- non-finite value must never reach the arithmetic.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

mock.fresh_epa()
mock.install_engine()
mock.load("log.lua")
local U = mock.load("core/util.lua") or _G.EnhancedPoliceAI.util

T.test("is_finite rejects nil, NaN and infinity", function()
	T.truthy(U.is_finite(0), "zero is finite")
	T.truthy(U.is_finite(-12.5), "negatives are finite")
	T.falsy(U.is_finite(nil), "nil is not finite")
	T.falsy(U.is_finite(0 / 0), "NaN is not finite")
	T.falsy(U.is_finite(math.huge), "infinity is not finite")
	T.falsy(U.is_finite("7"), "a string is not a finite number")
end)

T.test("num falls back for every non-finite input", function()
	T.eq(U.num(3, 99), 3)
	T.eq(U.num("3.5", 99), 3.5, "numeric strings convert")
	T.eq(U.num(nil, 99), 99)
	T.eq(U.num(0 / 0, 99), 99, "NaN takes the fallback")
	T.eq(U.num(math.huge, 99), 99, "infinity takes the fallback")
	T.eq(U.num({}, 99), 99)
end)

T.test("clamp bounds and coerces", function()
	T.eq(U.clamp(5, 0, 10), 5)
	T.eq(U.clamp(-1, 0, 10), 0)
	T.eq(U.clamp(11, 0, 10), 10)
	T.eq(U.clamp(nil, 2, 10), 2, "a nil clamps to the low bound rather than throwing")
end)

T.test("lerp interpolates and clamps t", function()
	T.eq(U.lerp(0, 10, 0.5), 5)
	T.eq(U.lerp(0, 10, -1), 0, "t below 0 clamps")
	T.eq(U.lerp(0, 10, 2), 10, "t above 1 clamps")
end)

T.test("saturate is 0 at 0, half at k, and never reaches 1", function()
	T.eq(U.saturate(0, 4), 0)
	T.near(U.saturate(4, 4), 0.5)
	T.lt(U.saturate(1e6, 4), 1, "the curve approaches but never reaches 1")
	T.eq(U.saturate(5, 0), 0, "a zero scale yields 0 rather than dividing by zero")
end)

T.test("try turns a throwing call into a false result", function()
	local ok, val = U.try(function() return 7 end)
	T.truthy(ok) T.eq(val, 7)

	ok, val = U.try(function() error("boom") end)
	T.falsy(ok, "a throwing body is reported, not propagated")
	T.eq(val, nil)

	ok = U.try(nil)
	T.falsy(ok, "a non-callable is a failure, not a crash")
end)

T.test("try forwards arguments", function()
	local _, val = U.try(function(a, b) return a + b end, 2, 3)
	T.eq(val, 5)
end)

T.test("get walks nested tables and stops at the first missing link", function()
	local t = { a = { b = { c = 42 } } }
	T.eq(U.get(t, "a", "b", "c"), 42)
	T.eq(U.get(t, "a", "x", "c"), nil)
	T.eq(U.get(t, "a", "b", "c", "d"), nil, "indexing past a scalar yields nil")
	T.eq(U.get(nil, "a"), nil)
end)

T.test("call yields nil for a missing object, missing method or throwing method", function()
	local obj = {
		good = function(self, n) return n * 2 end,
		bad = function() error("engine fault") end,
	}
	T.eq(U.call(obj, "good", 4), 8)
	T.eq(U.call(obj, "missing"), nil)
	T.eq(U.call(obj, "bad"), nil, "a throwing engine method yields nil")
	T.eq(U.call(nil, "good"), nil)
end)

T.test("copy_array and array_equal round-trip", function()
	local a = { 1, 2, 3 }
	local b = U.copy_array(a)
	T.neq(a, b, "the copy is a new table")
	T.truthy(U.array_equal(a, b))
	b[2] = 9
	T.falsy(U.array_equal(a, b))
	T.truthy(U.array_equal(nil, nil))
	T.falsy(U.array_equal(a, nil))
end)

T.test("keys_sorted gives a deterministic iteration order", function()
	local t = { zebra = 1, alpha = 2, mid = 3 }
	local keys = U.keys_sorted(t)
	T.deep_eq(keys, { "alpha", "mid", "zebra" })

	-- Mixed key types must still produce a total order rather than throwing,
	-- because group ids are numbers and unit keys are strings.
	local mixed = U.keys_sorted({ [2] = true, [1] = true, b = true, a = true })
	T.eq(#mixed, 4)
	T.deep_eq(mixed, { 1, 2, "a", "b" })
end)

T.test("count counts pairs, not just the array part", function()
	T.eq(U.count({ a = 1, b = 2, [1] = 3 }), 3)
	T.eq(U.count({}), 0)
	T.eq(U.count(nil), 0)
end)

T.test("set_from_array builds a lookup map", function()
	local s = U.set_from_array({ "flank", "charge" })
	T.truthy(s.flank) T.truthy(s.charge) T.falsy(s.murder)
	T.deep_eq(U.set_from_array(nil), {})
end)

T.test("index_of finds a value or returns nil", function()
	T.eq(U.index_of({ "a", "b", "c" }, "b"), 2)
	T.eq(U.index_of({ "a" }, "z"), nil)
	T.eq(U.index_of(nil, "a"), nil)
end)
