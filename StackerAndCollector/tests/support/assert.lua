-- Stacker And Collector :: headless test support -- assertions + runner
--
-- No external dependency. Each T.test(name, fn) is one unit: the body runs under
-- pcall, assertions raise on failure, and the test is recorded pass/fail.
-- T.report() prints a summary and returns true iff green.

local T = {
	passed = 0,
	failed = 0,
	failures = {}
}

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

function T.truthy(v, msg)
	if not v then
		error((msg or "expected a truthy value") .. " (got " .. tostring(v) .. ")", 2)
	end
end

function T.falsy(v, msg)
	if v then
		error((msg or "expected a falsy value") .. " (got " .. tostring(v) .. ")", 2)
	end
end

function T.nil_(v, msg)
	if v ~= nil then
		error((msg or "expected nil") .. " (got " .. tostring(v) .. ")", 2)
	end
end

function T.raises(fn, msg)
	if pcall(fn) then
		error(msg or "expected an error but none was raised", 2)
	end
end

function T.report()
	io.write("\n---------------------------------------------\n")
	io.write(string.format("Total: %d   Passed: %d   Failed: %d\n", T.passed + T.failed, T.passed, T.failed))

	if T.failed > 0 then
		io.write("Failures:\n")

		for _, f in ipairs(T.failures) do
			io.write("  - " .. f .. "\n")
		end
	end

	io.write("---------------------------------------------\n")

	return T.failed == 0
end

return T
