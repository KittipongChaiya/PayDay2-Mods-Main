-- core/util.lua -- the shared primitives every other module leans on.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	mock.fresh()
	return mock.load("core/util.lua")
end

T.test("clamp keeps a value inside its bounds", function()
	local U = fresh()
	T.eq(U.clamp(5, 0, 10), 5, "in range is unchanged")
	T.eq(U.clamp(-3, 0, 10), 0, "below the floor clamps up")
	T.eq(U.clamp(99, 0, 10), 10, "above the ceiling clamps down")
end)

T.test("clamp returns the floor when handed a non-number", function()
	local U = fresh()
	T.eq(U.clamp(nil, 2, 8), 2, "nil falls back to the floor rather than raising")
	T.eq(U.clamp("x", 2, 8), 2, "a string falls back to the floor")
end)

T.test("sorted_keys orders opaque engine keys deterministically", function()
	local U = fresh()
	-- unit:key() is userdata in-engine: it has no `<`. Sorting the raw keys must
	-- not be attempted; the tostring() projection is what gets ordered.
	local a, b, c = mock.opaque_key("c"), mock.opaque_key("a"), mock.opaque_key("b")
	local t = { [a] = 1, [b] = 2, [c] = 3 }
	local keys = U.sorted_keys(t)
	T.eq(#keys, 3, "every key is returned")
	T.eq(tostring(keys[1]), "key:a")
	T.eq(tostring(keys[2]), "key:b")
	T.eq(tostring(keys[3]), "key:c")
end)

T.test("sorted_keys returns the raw keys, not their projections", function()
	local U = fresh()
	local a = mock.opaque_key("a")
	local keys = U.sorted_keys({ [a] = 1 })
	T.truthy(mock.is_opaque_key(keys[1]), "the raw key comes back, usable for lookup")
	T.eq(keys[1], a, "identity is preserved")
end)

T.test("sorted_keys is stable across differing insertion orders", function()
	local U = fresh()
	local keys = {}
	for i = 1, 8 do keys[i] = mock.opaque_key(string.format("k%02d", i)) end

	local function order_of(seq)
		local t = {}
		for _, i in ipairs(seq) do t[keys[i]] = true end
		local out = {}
		for idx, k in ipairs(U.sorted_keys(t)) do out[idx] = tostring(k) end
		return table.concat(out, ",")
	end

	local forward = order_of({ 1, 2, 3, 4, 5, 6, 7, 8 })
	local backward = order_of({ 8, 7, 6, 5, 4, 3, 2, 1 })
	local shuffled = order_of({ 4, 1, 7, 2, 8, 5, 3, 6 })
	T.eq(backward, forward, "reverse insertion yields the same order")
	T.eq(shuffled, forward, "shuffled insertion yields the same order")
end)

T.test("try returns the function result on success", function()
	local U = fresh()
	local ok, value = U.try("ctx", function(a, b) return a + b end, 2, 3)
	T.truthy(ok, "success is reported")
	T.eq(value, 5, "the return value comes through")
end)

T.test("try swallows an error and reports failure instead of raising", function()
	local U = fresh()
	local ok, err = U.try("ctx", function() error("boom") end)
	T.falsy(ok, "failure is reported")
	T.truthy(tostring(err):find("boom"), "the original message survives")
end)

T.test("try counts errors per context and stops reporting after the cap", function()
	local U = fresh()
	for _ = 1, 10 do U.try("noisy", function() error("boom") end) end
	T.eq(U.error_count("noisy"), 10, "every failure is counted")
	T.eq(U.error_count("quiet"), 0, "an unrelated context is untouched")
end)

T.test("try logs a failure only once per context", function()
	local U = fresh()
	mock.clear_log()
	for _ = 1, 5 do U.try("spammy", function() error("boom") end) end
	local hits = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find("spammy", 1, true) then hits = hits + 1 end
	end
	T.eq(hits, 1, "a repeating error must not spam the console")
end)

T.test("alive_unit is false for nil, false for a dead unit, true for a live one", function()
	local U = fresh()
	T.falsy(U.alive_unit(nil), "nil is not alive")
	T.falsy(U.alive_unit(mock.unit({ alive = false })), "a dead unit is not alive")
	T.truthy(U.alive_unit(mock.unit({})), "a live unit is alive")
end)

T.test("alive_unit does not raise on a non-unit value", function()
	local U = fresh()
	-- The engine's alive() errors on a non-table; the mod must never hand it one.
	T.falsy(U.alive_unit(42), "a number is simply not alive")
	T.falsy(U.alive_unit("unit"), "a string is simply not alive")
end)

T.test("count returns the number of pairs in a hash table", function()
	local U = fresh()
	T.eq(U.count({}), 0)
	T.eq(U.count({ [mock.opaque_key("a")] = 1, [mock.opaque_key("b")] = 2 }), 2)
end)

T.test("report records a failure without raising", function()
	local U = fresh()
	T.truthy(pcall(function() U.report("ctx", "something went wrong") end))
	T.eq(U.error_count("ctx"), 1)
end)

T.test("report logs once per context, however often it is called", function()
	local U = fresh()
	mock.clear_log()
	for _ = 1, 20 do U.report("noisy", "boom") end
	local hits = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find("noisy", 1, true) then hits = hits + 1 end
	end
	T.eq(hits, 1)
	T.eq(U.error_count("noisy"), 20, "but every occurrence is still counted")
end)

T.test("report survives a nil message", function()
	local U = fresh()
	T.truthy(pcall(function() U.report("ctx", nil) end))
end)
