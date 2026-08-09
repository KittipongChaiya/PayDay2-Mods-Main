-- Civilian Intelligence :: guarded primitives
--
-- util is the layer every other module leans on to survive a hostile runtime: a
-- missing engine method, a mod that replaced one, a tweak value that came back nil.
-- Its whole job is to turn those into a documented fallback instead of an exception
-- raised inside civilian AI, so these tests are mostly about what it refuses to
-- propagate.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
local U = CI.util

T.test("util attaches itself to the mod namespace", function()
	T.truthy(type(U) == "table", "CI.util should be a table")
end)

--============================================================================
-- is_finite / num
--============================================================================

T.test("only real finite numbers are finite", function()
	T.truthy(U.is_finite(0), "0 is finite")
	T.truthy(U.is_finite(-12.5), "-12.5 is finite")
	T.falsy(U.is_finite(nil), "nil is not finite")
	T.falsy(U.is_finite("3"), "a numeric string is not itself a number")
	T.falsy(U.is_finite({}), "a table is not finite")
	T.falsy(U.is_finite(math.huge), "+inf is not finite")
	T.falsy(U.is_finite(-math.huge), "-inf is not finite")
	T.falsy(U.is_finite(0 / 0), "NaN is not finite")
end)

T.test("num coerces what it can and falls back for the rest", function()
	T.eq(U.num(7, 99), 7, "a finite number passes through")
	T.eq(U.num("7.5", 99), 7.5, "a numeric string converts")
	T.eq(U.num(nil, 99), 99, "nil takes the fallback")
	T.eq(U.num("banana", 99), 99, "a non-numeric string takes the fallback")
	T.eq(U.num({}, 99), 99, "a table takes the fallback")
	T.eq(U.num(0 / 0, 99), 99, "NaN takes the fallback -- it would poison every value downstream")
	T.eq(U.num(math.huge, 99), 99, "infinity takes the fallback")
end)

T.test("num can fall back to nil, which is how an absent input is reported", function()
	T.eq(U.num(nil, nil), nil, "no fallback means nil")
end)

--============================================================================
-- clamp / lerp / saturate / round_to
--============================================================================

T.test("clamp holds a value inside its range", function()
	T.eq(U.clamp(5, 0, 10), 5, "an in-range value is unchanged")
	T.eq(U.clamp(-3, 0, 10), 0, "below the floor clamps up")
	T.eq(U.clamp(30, 0, 10), 10, "above the ceiling clamps down")
end)

T.test("clamp treats an unusable value as the floor rather than raising", function()
	T.eq(U.clamp(nil, 2, 8), 2, "nil clamps to the floor")
	T.eq(U.clamp(0 / 0, 2, 8), 2, "NaN clamps to the floor")
	T.eq(U.clamp("nope", 2, 8), 2, "a non-numeric string clamps to the floor")
end)

T.test("lerp interpolates and clamps its parameter", function()
	T.eq(U.lerp(0, 10, 0), 0, "t=0 gives a")
	T.eq(U.lerp(0, 10, 1), 10, "t=1 gives b")
	T.eq(U.lerp(0, 10, 0.25), 2.5, "t=0.25 is a quarter of the way")
	T.eq(U.lerp(0, 10, -5), 0, "t below 0 clamps")
	T.eq(U.lerp(0, 10, 5), 10, "t above 1 clamps")
end)

T.test("saturate is 0 at zero, exactly half at the knee, and never reaches 1", function()
	T.eq(U.saturate(0, 4), 0, "no input is no output")
	T.near(U.saturate(4, 4), 0.5, 1e-9, "the knee is exactly half")
	T.lt(U.saturate(1e6, 4), 1, "the curve approaches but never reaches 1")
	T.gt(U.saturate(1e6, 4), 0.999, "and it does get close")
end)

T.test("saturate refuses to divide by a meaningless knee", function()
	T.eq(U.saturate(5, 0), 0, "a zero knee yields zero, not a division by zero")
	T.eq(U.saturate(-5, 4), 0, "a negative input yields zero")
end)

T.test("round_to snaps to a step and passes through a meaningless one", function()
	T.eq(U.round_to(1.24, 0.5), 1.0, "rounds down")
	T.eq(U.round_to(1.26, 0.5), 1.5, "rounds up")
	T.eq(U.round_to(7.3, 0), 7.3, "a zero step is the identity")
end)

--============================================================================
-- try / get / call -- the three engine guards
--============================================================================

T.test("try reports success and failure without ever propagating", function()
	local ok, v = U.try(function() return 42 end)
	T.truthy(ok, "a clean call succeeds")
	T.eq(v, 42, "and carries its result")

	local ok2, v2 = U.try(function() error("boom") end)
	T.falsy(ok2, "a throwing call fails")
	T.eq(v2, nil, "and carries no result")
end)

T.test("try treats a non-function as a failure, not a crash", function()
	local ok = U.try(nil)
	T.falsy(ok, "nil is a failed call -- callers hand this feature-detected methods")
	T.falsy(U.try(12), "a number is a failed call")
end)

T.test("get walks a nested table and stops at the first missing link", function()
	local t = { a = { b = { c = 7 } } }
	T.eq(U.get(t, "a", "b", "c"), 7, "a complete path resolves")
	T.eq(U.get(t, "a", "x", "c"), nil, "a missing link yields nil")
	T.eq(U.get(nil, "a"), nil, "a nil root yields nil")
end)

T.test("get does not raise when a path runs through a scalar", function()
	local t = { a = 5 }
	T.eq(U.get(t, "a", "b"), nil, "indexing past a number yields nil instead of raising")
end)

T.test("call invokes a method and returns its first result", function()
	local obj = { n = 3 }
	function obj:times(k) return self.n * k end
	T.eq(U.call(obj, "times", 4), 12, "the method runs with self bound")
end)

T.test("call yields nil for the three ways a game-version difference shows up", function()
	local obj = { n = 3 }
	function obj:boom() error("engine said no") end

	T.eq(U.call(nil, "times", 4), nil, "a missing object")
	T.eq(U.call(obj, "no_such_method"), nil, "a missing method")
	T.eq(U.call(obj, "boom"), nil, "a method that throws")
end)

T.test("call does not raise when indexing the object itself throws", function()
	-- A userdata proxy whose __index errors is exactly what a destroyed engine
	-- object looks like from Lua, and it must not take the caller with it.
	local hostile = setmetatable({}, { __index = function() error("destroyed") end })
	T.eq(U.call(hostile, "anything"), nil, "a hostile __index yields nil")
end)

--============================================================================
-- copy_array / array_equal
--============================================================================

T.test("copy_array snapshots an array and refuses anything else", function()
	local src = { 1, 2, 3 }
	local copy = U.copy_array(src)
	T.eq(#copy, 3, "the copy has the same length")
	copy[1] = 99
	T.eq(src[1], 1, "and mutating it leaves the original alone")
	T.eq(U.copy_array(nil), nil, "nil copies to nil")
	T.eq(U.copy_array(7), nil, "a scalar copies to nil")
end)

T.test("array_equal compares element by element", function()
	T.truthy(U.array_equal({ 1, 2 }, { 1, 2 }), "equal arrays match")
	T.truthy(U.array_equal(nil, nil), "two absent arrays match")
	T.falsy(U.array_equal({ 1, 2 }, { 1, 3 }), "differing elements do not match")
	T.falsy(U.array_equal({ 1 }, { 1, 2 }), "differing lengths do not match")
	T.falsy(U.array_equal({ 1 }, nil), "an array never matches nil")
end)
