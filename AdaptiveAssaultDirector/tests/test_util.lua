local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load("core/util.lua")
local U = AAD.util

T.test("util: clamp holds values inside the range", function()
	T.eq(U.clamp(5, 0, 10), 5)
	T.eq(U.clamp(-1, 0, 10), 0)
	T.eq(U.clamp(11, 0, 10), 10)
	T.eq(U.clamp(0, 0, 10), 0, "boundary values pass through")
end)

T.test("util: lerp interpolates and extrapolates linearly", function()
	T.near(U.lerp(0, 10, 0.5), 5)
	T.near(U.lerp(10, 0, 1), 0)
	T.near(U.lerp(2, 4, 0), 2)
end)

T.test("util: num falls back on non-numbers", function()
	T.eq(U.num(3, 7), 3)
	T.eq(U.num(nil, 7), 7)
	T.eq(U.num("3", 7), 7, "strings are not silently coerced")
end)

T.test("util: count sizes hash tables", function()
	T.eq(U.count({}), 0)
	T.eq(U.count({ a = 1, b = 2 }), 2)
	T.eq(U.count({ 1, 2, 3 }), 3)
end)
