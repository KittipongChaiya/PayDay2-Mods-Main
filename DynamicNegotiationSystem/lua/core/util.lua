-- Dynamic Negotiation System :: guarded primitives
--
-- The whole mod reads live engine state and feeds it into one arithmetic pipeline.
-- Two failure modes follow from that, and everything here exists to close them:
--
--   * a missing or throwing engine accessor must yield nil, never propagate -- so
--     every engine read goes through get()/call();
--   * a nil, NaN or infinity must never reach the formula, because it silently
--     poisons every value downstream of it -- so every raw number goes through
--     num(), which is the only place a fallback is chosen.
--
-- Pure Lua, no engine dependency: this module is fully exercised headless.

local DNS = _G.DynamicNegotiation

local U = {}
DNS.util = U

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

-- The saturating curve every "more of this is better, but with diminishing
-- returns" input runs through: x/(x+k), which is 0 at x=0, exactly 0.5 at x=k, and
-- approaches but never reaches 1. This is what stops a large hostage pool from
-- scaling linearly into an unbounded stall.
function U.saturate(x, k)
	x = U.num(x, 0)
	k = U.num(k, 0)
	if x <= 0 or k <= 0 then return 0 end
	return x / (x + k)
end

-- pcall wrapper with a uniform shape: returns ok, value. A non-callable argument
-- is a failure, not a crash -- callers hand this feature-detected engine methods.
function U.try(fn, ...)
	if type(fn) ~= "function" then return false, nil end
	local ok, res = pcall(fn, ...)
	if not ok then
		DNS.log:debug("guarded call failed: %s", tostring(res))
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

-- Hoisted out of U.call so a guarded read does not allocate a closure per call.
-- The trade path performs eight of these every second for a whole heist.
local function index_of(obj, key)
	return obj[key]
end

-- Invoke obj:method(...) if it exists, returning its first result. Yields nil when
-- the object is absent, the method is missing, or the engine call throws -- the
-- three ways a game-version difference or another mod shows up at runtime.
function U.call(obj, method, ...)
	if type(obj) ~= "table" and type(obj) ~= "userdata" then return nil end
	local ok_idx, fn = pcall(index_of, obj, method)
	if not ok_idx or type(fn) ~= "function" then return nil end
	local ok, res = U.try(fn, obj, ...)
	if not ok then return nil end
	return res
end

-- Shallow copy of an array. Used to snapshot a vanilla tweak-data leaf before it
-- is temporarily replaced, so the pristine values can always be put back.
function U.copy_array(t)
	if type(t) ~= "table" then return nil end
	local out = {}
	for i = 1, #t do out[i] = t[i] end
	return out
end
