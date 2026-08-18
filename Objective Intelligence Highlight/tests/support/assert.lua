-- Objective Intelligence Highlight :: headless test support -- assertions + runner
--
-- No external dependency (Lua has no standard test library). Each T.test(name, fn)
-- is one unit: the body runs under pcall, assertions raise on failure, and the
-- test is recorded pass/fail. T.report() prints a summary and returns true iff
-- everything passed.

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

function T.ne(a, b, msg)
	if a == b then
		error(string.format("%s (both %s)", msg or "ne failed", tostring(a)), 2)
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

function T.raises(fn, msg)
	if pcall(fn) then error(msg or "expected an error but none was raised", 2) end
end

-- Assert that an array-like table contains exactly the given values, order-free.
function T.same_set(got, want, msg)
	local seen, n_got = {}, 0
	for _, v in ipairs(got or {}) do
		seen[v] = true
		n_got = n_got + 1
	end
	local n_want = 0
	for _, v in ipairs(want or {}) do
		n_want = n_want + 1
		if not seen[v] then
			error(string.format("%s (missing %s)", msg or "set mismatch", tostring(v)), 2)
		end
	end
	if n_got ~= n_want then
		error(string.format("%s (size %d, expected %d)", msg or "set mismatch", n_got, n_want), 2)
	end
end

-- Count the entries of a map-like table (Lua has no built-in for this).
function T.count(t)
	local n = 0
	for _ in pairs(t or {}) do n = n + 1 end
	return n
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
