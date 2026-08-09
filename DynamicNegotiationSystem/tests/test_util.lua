-- Dynamic Negotiation System :: unit tests for core/util.lua
--
-- util is the guard layer every other module leans on: if a bad engine value can
-- reach the formula as a nil or a NaN, the whole negotiation value becomes NaN and
-- every lever silently misbehaves. These tests pin that down.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")

local U = _G.DynamicNegotiation.util

T.test("clamp bounds a value from both sides and passes the middle through", function()
	T.eq(U.clamp(5, 0, 1), 1)
	T.eq(U.clamp(-5, 0, 1), 0)
	T.eq(U.clamp(0.25, 0, 1), 0.25)
end)

T.test("clamp returns the low bound for a non-number", function()
	T.eq(U.clamp(nil, 2, 9), 2)
	T.eq(U.clamp("x", 2, 9), 2)
end)

T.test("lerp interpolates and clamps t to [0,1]", function()
	T.eq(U.lerp(10, 20, 0.5), 15)
	T.eq(U.lerp(10, 20, -3), 10)
	T.eq(U.lerp(10, 20, 3), 20)
end)

T.test("saturate is monotone, bounded below 1, and has diminishing returns", function()
	-- The core fairness property: doubling the pool must NOT double the value.
	local a, b = U.saturate(4, 4), U.saturate(8, 4)
	T.near(a, 0.5, 1e-9, "pool == k should sit exactly at half")
	T.lt(a, b, "saturate must be monotone increasing")
	T.lt(b, 2 * a, "saturate must have diminishing returns")
	T.lt(U.saturate(1e6, 4), 1, "saturate must never reach 1")
	T.eq(U.saturate(0, 4), 0)
end)

T.test("saturate with a non-positive k degrades to 0 instead of dividing by zero", function()
	T.eq(U.saturate(5, 0), 0)
	T.eq(U.saturate(5, -1), 0)
end)

T.test("num coerces junk to the fallback, including NaN and infinity", function()
	local nan = 0 / 0
	local inf = math.huge
	T.eq(U.num(nil, 7), 7)
	T.eq(U.num("abc", 7), 7)
	T.eq(U.num({}, 7), 7)
	T.eq(U.num(nan, 7), 7, "NaN must not propagate into the formula")
	T.eq(U.num(inf, 7), 7, "infinity must not propagate into the formula")
	T.eq(U.num(-inf, 7), 7)
	T.eq(U.num(3.5, 7), 3.5)
	T.eq(U.num("3.5", 7), 3.5, "numeric strings are accepted")
end)

T.test("is_finite rejects NaN and infinity but accepts ordinary numbers", function()
	T.truthy(U.is_finite(0))
	T.truthy(U.is_finite(-12.5))
	T.falsy(U.is_finite(0 / 0))
	T.falsy(U.is_finite(math.huge))
	T.falsy(U.is_finite(nil))
end)

T.test("try returns the value on success and nil on a throwing callee", function()
	local ok, v = U.try(function(a, b) return a + b end, 2, 3)
	T.truthy(ok)
	T.eq(v, 5)

	local ok2, v2 = U.try(function() error("boom") end)
	T.falsy(ok2, "a throwing callee must be reported, not re-raised")
	T.eq(v2, nil)
end)

T.test("try never raises even when handed a non-function", function()
	local ok = U.try(nil)
	T.falsy(ok)
	T.falsy(U.try("not callable"))
end)

T.test("get walks a nested table and yields nil at the first missing link", function()
	local t = { a = { b = { c = 42 } } }
	T.eq(U.get(t, "a", "b", "c"), 42)
	T.eq(U.get(t, "a", "nope", "c"), nil)
	T.eq(U.get(nil, "a"), nil)
	T.eq(U.get(t, "a", "b", "c", "d"), nil, "indexing past a scalar must not throw")
end)

T.test("call invokes a method and returns nil when the method is absent", function()
	local obj = { n = 3 }
	function obj:double() return self.n * 2 end
	function obj:blow_up() error("engine said no") end

	T.eq(U.call(obj, "double"), 6)
	T.eq(U.call(obj, "missing"), nil)
	T.eq(U.call(nil, "double"), nil)
	T.eq(U.call(obj, "blow_up"), nil, "a throwing engine accessor must yield nil, not propagate")
end)

T.test("copy_array produces an independent shallow copy", function()
	local src = { 30, 30, 30 }
	local cp = U.copy_array(src)
	T.arrays_equal(src, cp)
	cp[1] = 99
	T.eq(src[1], 30, "mutating the copy must not touch the source")
	T.eq(cp[1], 99)
end)

T.test("copy_array refuses anything that is not a table", function()
	T.eq(U.copy_array(nil), nil)
	T.eq(U.copy_array(7), nil)
end)
