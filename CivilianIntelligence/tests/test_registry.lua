-- Civilian Intelligence :: the civilian registry
--
-- One memory record per civilian, keyed by unit key. The interesting part is not
-- storage, it is DISPOSAL: a heist can spawn hundreds of civilians, and a registry
-- that only ever grew would be a slow leak that showed up as a stutter an hour in.
--
-- Cleanup is amortised rather than swept: every event advances a cursor by one and
-- inspects exactly that entry. Cost is O(1) per event, the whole registry is covered
-- over time, and -- crucially -- the mod still owns no timer and polls nothing.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("mind/memory.lua")
mock.load("runtime/registry.lua")
local G, M = CI.registry, CI.memory

local HL = 20
local function unit(dead) return { _dead = dead or false } end
local function always_alive() return true end

--============================================================================
-- holding a civilian
--============================================================================

T.test("touching a civilian creates its record once", function()
	G.reset()
	local a = G.touch("u1", unit(), 0)
	local b = G.touch("u1", unit(), 5)
	T.eq(a, b, "the same civilian keeps the same record")
	T.eq(G.count(), 1, "and is held once")
end)

T.test("a record carries a memory the appraisal can use", function()
	G.reset()
	local e = G.touch("u1", unit(), 0)
	T.eq(type(e.mem), "table", "the record holds a memory")
	T.eq(M.value(e.mem, "sight", 0, HL), 0, "which starts empty")
end)

T.test("different civilians get different records", function()
	G.reset()
	local a = G.touch("u1", unit(), 0)
	local b = G.touch("u2", unit(), 0)
	T.neq(a, b, "two civilians must not share a memory")
	T.eq(G.count(), 2, "and both are held")
end)

T.test("a civilian can be looked up without being created", function()
	G.reset()
	T.eq(G.get("u1"), nil, "an unknown civilian is not conjured into existence")
	T.eq(G.count(), 0, "and looking does not add one")
	G.touch("u1", unit(), 0)
	T.neq(G.get("u1"), nil, "a known one is found")
end)

T.test("an unusable key never creates a phantom entry", function()
	G.reset()
	T.eq(G.touch(nil, unit(), 0), nil, "a nil key is refused")
	T.eq(G.count(), 0, "and nothing was stored")
end)

--============================================================================
-- disposal
--============================================================================

T.test("forgetting a civilian removes it", function()
	G.reset()
	G.touch("u1", unit(), 0)
	G.touch("u2", unit(), 0)
	T.truthy(G.forget("u1"), "the civilian was there to forget")
	T.eq(G.count(), 1, "and is gone")
	T.eq(G.get("u1"), nil, "with nothing left behind")
	T.falsy(G.forget("u1"), "forgetting it twice is harmless")
end)

T.test("the registry stays consistent through heavy churn", function()
	-- Removal is a swap with the last entry, which is the classic place to get an
	-- index wrong and silently lose or duplicate a civilian.
	G.reset()
	for i = 1, 200 do G.touch("u" .. i, unit(), 0) end
	for i = 1, 200, 2 do G.forget("u" .. i) end
	T.eq(G.count(), 100, "exactly the even-numbered civilians remain")
	for i = 2, 200, 2 do
		T.neq(G.get("u" .. i), nil, "u" .. i .. " must still be reachable")
	end
	for i = 1, 200, 2 do
		T.eq(G.get("u" .. i), nil, "u" .. i .. " must be gone")
	end
end)

T.test("reset empties the registry", function()
	G.reset()
	for i = 1, 10 do G.touch("u" .. i, unit(), 0) end
	G.reset()
	T.eq(G.count(), 0, "nothing survives a heist ending")
end)

--============================================================================
-- amortised cleanup
--============================================================================

T.test("one sweep step inspects exactly one civilian", function()
	G.reset()
	for i = 1, 5 do
		local e = G.touch("u" .. i, unit(), 0)
		M.observe(e.mem, "sight", 1, 0, HL)
	end
	local seen = {}
	for _ = 1, 5 do
		local inspected = G.sweep(0, HL, always_alive)
		if inspected then seen[inspected] = true end
	end
	local n = 0
	for _ in pairs(seen) do n = n + 1 end
	T.eq(n, 5, "five steps cover five civilians -- the cursor rotates")
end)

T.test("a civilian that left the world is dropped", function()
	G.reset()
	local dead = unit(true)
	local e = G.touch("gone", dead, 0)
	M.observe(e.mem, "sight", 1, 0, HL)
	-- The survivor needs something to remember, or it would be disposable for the
	-- other reason and the test would pass without proving anything about liveness.
	M.observe(G.touch("here", unit(), 0).mem, "sight", 1, 0, HL)

	for _ = 1, 4 do G.sweep(0, HL, function(u) return not u._dead end) end
	T.eq(G.get("gone"), nil, "the dead civilian is released")
	T.neq(G.get("here"), nil, "the living one is kept")
end)

T.test("a civilian who has calmed down completely is dropped", function()
	-- The bound on the registry is not just death: a civilian who heard something
	-- an hour ago and has forgotten it entirely costs nothing to re-create.
	G.reset()
	local e = G.touch("calm", unit(), 0)
	M.observe(e.mem, "sight", 1, 0, HL)
	T.neq(G.get("calm"), nil, "still remembered while the memory is warm")

	for _ = 1, 3 do G.sweep(0, HL, always_alive) end
	T.neq(G.get("calm"), nil, "and not dropped while it still remembers")

	for _ = 1, 3 do G.sweep(HL * 40, HL, always_alive) end
	T.eq(G.get("calm"), nil, "but released once the memory has faded to nothing")
end)

T.test("a civilian who still remembers something is kept", function()
	G.reset()
	local e = G.touch("busy", unit(), 0)
	M.observe(e.mem, "gunfire", 5, 0, HL)
	for _ = 1, 10 do G.sweep(1, HL, always_alive) end
	T.neq(G.get("busy"), nil, "an active memory is never swept away")
end)

T.test("sweeping an empty registry is harmless", function()
	G.reset()
	T.eq(G.sweep(0, HL, always_alive), nil, "there is nothing to inspect")
	T.eq(G.count(), 0, "and nothing happens")
end)

T.test("sweeping survives a missing liveness test", function()
	G.reset()
	G.touch("u1", unit(), 0)
	local ok = pcall(function() G.sweep(0, HL, nil) end)
	T.truthy(ok, "a nil predicate must not raise inside a hook body")
end)

T.test("the cursor survives entries disappearing under it", function()
	G.reset()
	for i = 1, 20 do G.touch("u" .. i, unit(true), 0) end
	local ok = pcall(function()
		for _ = 1, 100 do G.sweep(0, HL, function(u) return not u._dead end) end
	end)
	T.truthy(ok, "sweeping a registry that empties itself must not raise")
	T.eq(G.count(), 0, "and it does empty")
end)

--============================================================================
-- diagnostics
--============================================================================

T.test("the registry can list what it holds, for the selftest", function()
	G.reset()
	G.touch("u1", unit(), 0)
	G.touch("u2", unit(), 0)
	local keys = G.keys()
	T.eq(#keys, 2, "both civilians are listed")
end)
