-- Adaptive Assault Director :: headless test support -- assertion + runner
-- Same shape as the Enhanced Police AI harness: T.test(name, fn) is one unit,
-- assertions raise, T.report() summarises and returns true iff green.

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

function T.report()
	io.write(string.format("\n%d passed, %d failed\n", T.passed, T.failed))
	for _, f in ipairs(T.failures) do
		io.write("  FAIL  " .. f .. "\n")
	end
	return T.failed == 0
end

return T
