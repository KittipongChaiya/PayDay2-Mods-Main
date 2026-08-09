-- Civilian Intelligence :: guarded primitives
--
-- This mod runs inside civilian AI, on hook bodies the engine invokes in the middle
-- of a detection pass. An exception raised there is not a mod bug, it is a crash --
-- so two failure modes have to be closed everywhere, and everything here exists to
-- close them:
--
--   * a missing or throwing engine accessor must yield nil, never propagate -- so
--     every engine read goes through get()/call();
--   * a nil, NaN or infinity must never reach the appraisal arithmetic, because it
--     silently poisons every value downstream of it -- so every raw number goes
--     through num(), which is the only place a fallback is chosen.
--
-- Pure Lua, no engine dependency: this module is fully exercised headless.

local CI = _G.CivilianIntelligence

local U = {}
CI.util = U

local huge = math.huge

-- True only for a real, finite number. NaN is the interesting case: it is the one
-- value that is not equal to itself, which is how it is detected here.
function U.is_finite(v)
	return type(v) == "number" and v == v and v ~= huge and v ~= -huge
end

-- Coerce v to a finite number, falling back to `default` for anything else
-- (nil, tables, non-numeric strings, NaN, +/-infinity). Numeric strings convert.
function U.num(v, default)
	if type(v) == "string" then v = tonumber(v) end
	if U.is_finite(v) then return v end
	return default
end

function U.clamp(v, lo, hi)
	v = U.num(v, lo)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

function U.lerp(a, b, t)
	a, b = U.num(a, 0), U.num(b, 0)
	t = U.clamp(t, 0, 1)
	return a + (b - a) * t
end

-- The saturating curve every "more of this raises my confidence, but with
-- diminishing returns" input runs through: x/(x+k), which is 0 at x=0, exactly 0.5
-- at x=k, and approaches but never reaches 1. This is what stops a roomful of
-- panicking neighbours from summing into a certainty no single civilian earned.
function U.saturate(x, k)
	x = U.num(x, 0)
	k = U.num(k, 0)
	if x <= 0 or k <= 0 then return 0 end
	return x / (x + k)
end

-- Round to the nearest multiple of `step`. Used to make timing outputs compare
-- stably (an unrounded float difference re-triggers work that has not changed).
function U.round_to(v, step)
	v = U.num(v, 0)
	step = U.num(step, 0)
	if step <= 0 then return v end
	return math.floor(v / step + 0.5) * step
end

-- pcall wrapper with a uniform shape: returns ok, value. A non-callable argument
-- is a failure, not a crash -- callers hand this feature-detected engine methods.
function U.try(fn, ...)
	if type(fn) ~= "function" then return false, nil end
	local ok, res = pcall(fn, ...)
	if not ok then
		CI.log:debug("guarded call failed: %s", tostring(res))
		return false, nil
	end
	return true, res
end

-- Walk a nested table by key, yielding nil at the first missing or non-table link.
-- Indexing past a scalar returns nil instead of raising.
function U.get(t, ...)
	local cur = t
	for i = 1, select("#", ...) do
		if type(cur) ~= "table" then return nil end
		cur = cur[(select(i, ...))]
	end
	return cur
end

-- Invoke obj:method(...) if it exists, returning its first result. Yields nil when
-- the object is absent, the method is missing, or the engine call throws -- the
-- three ways a game-version difference or another mod shows up at runtime. The
-- index itself is guarded too: a destroyed engine object's __index can raise.
-- The guarded index is a module-local taking its receiver as an argument, NOT a
-- closure built per call. U.call is the mod's most-used primitive -- reached from
-- hook bodies many times per frame -- and allocating a closure each time handed the
-- collector hundreds of short-lived objects per frame from inside the engine's own
-- task drain.
local function index_of(obj, method)
	return obj[method]
end

function U.call(obj, method, ...)
	if type(obj) ~= "table" and type(obj) ~= "userdata" then return nil end
	local ok_idx, fn = pcall(index_of, obj, method)
	if not ok_idx or type(fn) ~= "function" then return nil end
	local ok, res = U.try(fn, obj, ...)
	if not ok then return nil end
	return res
end

-- Shallow copy of an array. Used to snapshot a vanilla value before it is
-- temporarily adjusted, so the pristine one can always be put back.
function U.copy_array(t)
	if type(t) ~= "table" then return nil end
	local out = {}
	for i = 1, #t do out[i] = t[i] end
	return out
end

function U.array_equal(a, b)
	if a == nil and b == nil then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	if #a ~= #b then return false end
	for i = 1, #a do
		if a[i] ~= b[i] then return false end
	end
	return true
end
