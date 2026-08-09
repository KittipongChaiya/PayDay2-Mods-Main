-- Enhanced Police AI :: guarded primitives
--
-- The mod reads live director state and feeds it into one scoring pipeline. Three
-- failure modes follow from that, and everything here exists to close them:
--
--   * a missing or throwing engine accessor must yield nil, never propagate -- so
--     every engine read goes through get()/call();
--   * a nil, NaN or infinity must never reach the arithmetic, because it silently
--     poisons everything downstream -- so every raw number goes through num();
--   * `pairs` order is undefined, so any decision that depends on iteration order
--     is non-deterministic -- keys_sorted() is the only sanctioned way to walk a
--     map when the result feeds a decision.
--
-- Pure Lua, no engine dependency: fully exercised headless.

local EPA = _G.EnhancedPoliceAI

local U = {}
EPA.util = U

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

-- The saturating curve every "more of this is worse, with diminishing returns"
-- input runs through: x/(x+k), which is 0 at x=0, exactly 0.5 at x=k, and
-- approaches but never reaches 1. Keeps every threat contribution bounded, so no
-- single signal can dominate the score however extreme it gets.
function U.saturate(x, k)
	x = U.num(x, 0)
	k = U.num(k, 0)
	if x <= 0 or k <= 0 then return 0 end
	return x / (x + k)
end

-- Round to the nearest multiple of `step`. Used to make scores compare stably: an
-- unrounded float difference re-triggers work that has not meaningfully changed.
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
		EPA.log:debug("guarded call failed: %s", tostring(res))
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
-- three ways a game-version difference or another mod shows up at runtime.
function U.call(obj, method, ...)
	if type(obj) ~= "table" and type(obj) ~= "userdata" then return nil end
	local ok_idx, fn = pcall(function() return obj[method] end)
	if not ok_idx or type(fn) ~= "function" then return nil end
	local ok, res = U.try(fn, obj, ...)
	if not ok then return nil end
	return res
end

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

-- Sorted key list, the only sanctioned way to iterate a map whose order can affect
-- a decision (I5). Group ids are numbers and unit keys are strings, so the
-- comparator has to impose a total order across mixed types rather than throwing:
-- numbers sort before strings, and each type sorts naturally within itself.
local function key_less(a, b)
	local ta, tb = type(a), type(b)
	if ta == tb then
		if ta == "number" or ta == "string" then return a < b end
		return tostring(a) < tostring(b)
	end
	if ta == "number" then return true end
	if tb == "number" then return false end
	return ta < tb
end

function U.keys_sorted(t)
	local keys = {}
	if type(t) ~= "table" then return keys end
	for k in pairs(t) do keys[#keys + 1] = k end
	table.sort(keys, key_less)
	return keys
end

function U.count(t)
	if type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

-- Array -> lookup map. This is the shape vanilla itself builds from a unit's
-- tactics list (groupaistatebesiege.lua:3007).
function U.set_from_array(arr)
	local out = {}
	if type(arr) ~= "table" then return out end
	for i = 1, #arr do
		local v = arr[i]
		if v ~= nil then out[v] = true end
	end
	return out
end

function U.index_of(arr, value)
	if type(arr) ~= "table" then return nil end
	for i = 1, #arr do
		if arr[i] == value then return i end
	end
	return nil
end

return U
