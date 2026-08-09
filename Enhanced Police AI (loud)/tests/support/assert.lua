-- Enhanced Police AI :: headless test support -- assertion + runner framework
--
-- No external dependency (Lua has no standard test lib). Each T.test(name, fn) is
-- one unit: the body runs under pcall, assertions raise on failure, and the test
-- is recorded pass/fail. T.report() prints a summary and returns true iff green.

local T = { passed = 0, failed = 0, failures = {} }

function T.test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		T.passed = T.passed + 1
		io.write(string.format("  ok    %s\n", name))
	else
		T.failed = T.failed + 1
		T.failures[#T.failures + 1] = name .. "  ->  " .. tostring(err)
		io.write(string.format("  FAIL  %s\n           %s\n", name, tostring(err)))
	end
end

function T.eq(a, b, msg)
	if a ~= b then
		error(string.format("%s (expected %s, got %s)", msg or "eq failed", tostring(b), tostring(a)), 2)
	end
end

function T.neq(a, b, msg)
	if a == b then
		error(string.format("%s (expected something other than %s)", msg or "neq failed", tostring(b)), 2)
	end
end

function T.truthy(v, msg)
	if not v then error((msg or "expected a truthy value") .. " (got " .. tostring(v) .. ")", 2) end
end

function T.falsy(v, msg)
	if v then error((msg or "expected a falsy value") .. " (got " .. tostring(v) .. ")", 2) end
end

function T.near(a, b, eps, msg)
	eps = eps or 1e-6
	if math.abs((a or 0) - (b or 0)) > eps then
		error(string.format("%s (|%s - %s| > %s)", msg or "near failed", tostring(a), tostring(b), tostring(eps)), 2)
	end
end

-- a < b, with the failure message spelling out both sides (the usual reason a
-- monotonicity assertion fails is that both sides are equal, which `truthy` hides).
function T.lt(a, b, msg)
	if not (a < b) then
		error(string.format("%s (expected %s < %s)", msg or "lt failed", tostring(a), tostring(b)), 2)
	end
end

function T.lte(a, b, msg)
	if not (a <= b) then
		error(string.format("%s (expected %s <= %s)", msg or "lte failed", tostring(a), tostring(b)), 2)
	end
end

function T.raises(fn, msg)
	if pcall(fn) then error(msg or "expected an error but none was raised", 2) end
end

-- Membership in an array. Used wherever an order-independent "the plan named this
-- group" assertion reads better than indexing.
function T.contains(arr, needle, msg)
	if type(arr) == "table" then
		for i = 1, #arr do
			if arr[i] == needle then return end
		end
	end
	error(string.format("%s (%s not found)", msg or "contains failed", tostring(needle)), 2)
end

--============================================================================
-- Deep structural comparison
--============================================================================
-- The dormancy invariant (I1) is "a full cycle wrote nothing", which can only be
-- asserted by comparing a whole live-state tree before and after. diff() returns
-- nil when the trees match, or a dotted path to the first difference -- naming the
-- exact field a leak would have touched, which is what makes the failure useful.
--
-- Cycles are handled by tracking visited pairs; identical table references are
-- equal by definition and short-circuit.
local function diff(a, b, path, seen)
	if a == b then return nil end

	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return string.format("%s: type %s vs %s", path, ta, tb)
	end
	-- Two closures are compared by identity, which is never what a test means:
	-- independently-built trees carry distinct closures for the same method. Same
	-- type is the strongest useful statement about a function here.
	if ta == "function" then return nil end
	if ta ~= "table" then
		return string.format("%s: %s vs %s", path, tostring(a), tostring(b))
	end

	seen = seen or {}
	local key = tostring(a) .. "|" .. tostring(b)
	if seen[key] then return nil end
	seen[key] = true

	for k, va in pairs(a) do
		local sub = diff(va, b[k], path .. "." .. tostring(k), seen)
		if sub then return sub end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return string.format("%s.%s: absent vs %s", path, tostring(k), tostring(b[k]))
		end
	end
	return nil
end

T.diff = function(a, b) return diff(a, b, "<root>", nil) end

function T.deep_eq(a, b, msg)
	local d = diff(a, b, "<root>", nil)
	if d then error((msg or "deep_eq failed") .. " -- " .. d, 2) end
end

function T.deep_neq(a, b, msg)
	if not diff(a, b, "<root>", nil) then
		error(msg or "expected the two trees to differ", 2)
	end
end

function T.report()
	io.write("\n---------------------------------------------\n")
	io.write(string.format("Total: %d   Passed: %d   Failed: %d\n", T.passed + T.failed, T.passed, T.failed))
	if T.failed > 0 then
		io.write("Failures:\n")
		for _, f in ipairs(T.failures) do io.write("  - " .. f .. "\n") end
	end
	io.write("---------------------------------------------\n")
	return T.failed == 0
end

return T
