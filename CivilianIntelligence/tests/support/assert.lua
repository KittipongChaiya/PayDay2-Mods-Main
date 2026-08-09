-- Civilian Intelligence :: headless test support -- assertion + runner framework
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

-- Ordering assertions spell out both sides: the usual reason a monotonicity check
-- fails is that the two values are equal, which a bare `truthy` would hide.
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

function T.gt(a, b, msg)
	if not (a > b) then
		error(string.format("%s (expected %s > %s)", msg or "gt failed", tostring(a), tostring(b)), 2)
	end
end

function T.gte(a, b, msg)
	if not (a >= b) then
		error(string.format("%s (expected %s >= %s)", msg or "gte failed", tostring(a), tostring(b)), 2)
	end
end

-- Within [lo, hi] inclusive. The bound assertions in this mod are nearly all range
-- checks on a clamped value, so they get a first-class helper.
function T.between(v, lo, hi, msg)
	if type(v) ~= "number" or v ~= v or v < lo or v > hi then
		error(string.format("%s (expected %s in [%s, %s])", msg or "between failed",
			tostring(v), tostring(lo), tostring(hi)), 2)
	end
end

function T.raises(fn, msg)
	if pcall(fn) then error(msg or "expected an error but none was raised", 2) end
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
