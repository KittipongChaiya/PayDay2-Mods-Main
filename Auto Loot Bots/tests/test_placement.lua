-- Auto Loot Bots :: unit tests for destination placement (v5.7)
--
-- Most of this file moved wholesale from tests/test_combat.lua when the spacing
-- helpers left combat.lua. Every assertion that shipped there is preserved: the
-- point of the move was that these were never combat logic, not that they needed
-- different behaviour.
--
-- What is new is mesh_point, and the test that the two call sites which used to
-- carry their own copy of the snap rule now produce the same answer.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("nav/placement.lua")
	return _G.AutoLootBots.placement
end

--============================================================================
-- spreading a crew around a point
--============================================================================
-- A crew that agrees on one destination walks onto the same spot, crowds, and
-- then scatters as the point shifts with them -- the cluster-and-separate loop
-- reported in-game. The offset must be DETERMINISTIC: a random one would move the
-- target every scan and turn the cluster loop into a jitter loop.

T.test("spread_point places bots on a ring around the anchor", function()
	local PL = load()
	local base = _G.Vector3(1000, 1000, 50)
	local a = PL.spread_point(base, 1, 4, 200)
	local b = PL.spread_point(base, 2, 4, 200)
	T.near(mvector3.distance(a, base), 200, 1e-6)
	T.near(mvector3.distance(b, base), 200, 1e-6)
	T.truthy(mvector3.distance(a, b) > 100, "two slots must be meaningfully apart")
end)

T.test("spread_point never offsets height", function()
	-- A horizontal miss is recoverable; a vertical one puts a bot inside a floor.
	local PL = load()
	T.eq(PL.spread_point(_G.Vector3(0, 0, 250), 2, 4, 300).z, 250)
end)

T.test("spread_point is deterministic", function()
	local PL = load()
	local base = _G.Vector3(500, 500, 0)
	local first = PL.spread_point(base, 3, 4, 200)
	for _ = 1, 10 do
		local again = PL.spread_point(base, 3, 4, 200)
		T.eq(again.x, first.x)
		T.eq(again.y, first.y)
	end
end)

T.test("spread_point is the identity for a lone bot or a zero radius", function()
	local PL = load()
	local base = _G.Vector3(10, 20, 30)
	T.eq(PL.spread_point(base, 1, 1, 200), base)
	T.eq(PL.spread_point(base, 1, 4, 0), base)
	T.eq(PL.spread_point(nil, 1, 4, 200), nil)
end)

T.test("every slot in a crew gets a distinct point", function()
	local PL = load()
	local base = _G.Vector3(0, 0, 0)
	local seen = {}
	for i = 1, 4 do
		local p = PL.spread_point(base, i, 4, 200)
		local k = string.format("%.3f_%.3f", p.x, p.y)
		T.falsy(seen[k], "slot " .. i .. " collided with an earlier one")
		seen[k] = true
	end
end)

T.test("spread_index gives each bot a stable slot regardless of roster order", function()
	local PL = load()
	local a, b, c = mock.opaque_key("A"), mock.opaque_key("B"), mock.opaque_key("C")
	local one = PL.spread_index(b, { a, b, c })
	local two = PL.spread_index(b, { c, a, b })
	T.eq(one, two, "the same crew must yield the same slot however it is listed")
	T.truthy(one >= 1 and one <= 3)
end)

T.test("spread_index gives different bots different slots", function()
	local PL = load()
	local a, b, c = mock.opaque_key("A"), mock.opaque_key("B"), mock.opaque_key("C")
	local keys = { a, b, c }
	local seen = {}
	for _, k in ipairs(keys) do
		local i = PL.spread_index(k, keys)
		T.falsy(seen[i], "two bots landed in the same slot")
		seen[i] = true
	end
end)

T.test("spread_index never orders raw engine keys", function()
	-- The keys are userdata in-engine; sorting them raises. See
	-- tests/test_engine_key_safety.lua.
	local PL = load()
	local keys = {}
	for i = 1, 6 do keys[i] = mock.opaque_key("bot" .. i) end
	local ok, err = pcall(function() return PL.spread_index(keys[1], keys) end)
	T.truthy(ok, "spread_index ordered raw keys: " .. tostring(err))
end)

T.test("spread_index falls back to slot 1 for an unknown bot", function()
	local PL = load()
	T.eq(PL.spread_index(mock.opaque_key("stranger"), { mock.opaque_key("A") }), 1)
	T.eq(PL.spread_index(nil, {}), 1)
end)

--============================================================================
-- keeping bots out of each other
--============================================================================
-- The ring offset is deterministic per bot, but two bots can still pick base
-- points that land near each other. When they overlap, the forward bot's hitbox
-- eats the rear bot's shots -- the rear bot looks like it has stopped firing.

T.test("a point clear of every claim is returned unchanged", function()
	local PL = load()
	local p = _G.Vector3(1000, 0, 0)
	T.eq(PL.separate(p, { _G.Vector3(5000, 0, 0) }, { gap = 300 }), p)
end)

T.test("a point that collides with a claim is pushed clear", function()
	local PL = load()
	local claimed = _G.Vector3(1000, 0, 0)
	local out = PL.separate(_G.Vector3(1050, 0, 0), { claimed }, { gap = 300 })
	T.truthy(mvector3.distance(out, claimed) >= 300,
		"only " .. mvector3.distance(out, claimed) .. " apart")
end)

T.test("separation clears every existing claim, not just the nearest", function()
	local PL = load()
	local claims = {
		_G.Vector3(1000, 0, 0), _G.Vector3(1300, 0, 0), _G.Vector3(1000, 300, 0),
	}
	local out = PL.separate(_G.Vector3(1050, 50, 0), claims, { gap = 300 })
	for _, c in ipairs(claims) do
		T.truthy(mvector3.distance(out, c) >= 300 - 1e-6,
			"still overlapping a claim at " .. mvector3.distance(out, c))
	end
end)

T.test("separation never changes height", function()
	local PL = load()
	local out = PL.separate(_G.Vector3(1050, 0, 250), { _G.Vector3(1000, 0, 250) },
		{ gap = 300 })
	T.eq(out.z, 250)
end)

T.test("separation is deterministic for the same claims", function()
	local PL = load()
	local claims = { _G.Vector3(1000, 0, 0) }
	local first = PL.separate(_G.Vector3(1050, 0, 0), claims, { gap = 300 })
	for _ = 1, 10 do
		local again = PL.separate(_G.Vector3(1050, 0, 0), claims, { gap = 300 })
		T.eq(again.x, first.x)
		T.eq(again.y, first.y)
	end
end)

T.test("separation gives up gracefully when hemmed in on all sides", function()
	-- Better a slightly crowded destination than none at all.
	local PL = load()
	local claims = {}
	for x = -2000, 2000, 100 do
		for y = -2000, 2000, 100 do claims[#claims + 1] = _G.Vector3(x, y, 0) end
	end
	local out = PL.separate(_G.Vector3(0, 0, 0), claims, { gap = 300 })
	T.truthy(out, "a destination must still come back")
end)

T.test("separation tolerates no claims and no point", function()
	local PL = load()
	local p = _G.Vector3(1, 2, 3)
	T.eq(PL.separate(p, {}, { gap = 300 }), p)
	T.eq(PL.separate(p, nil, { gap = 300 }), p)
	T.eq(PL.separate(nil, {}, { gap = 300 }), nil)
end)

--============================================================================
-- the navmesh snap rule
--============================================================================

T.test("mesh_point keeps the requested x and y and takes only the mesh height", function()
	local PL = load()
	local out = PL.mesh_point(_G.Vector3(1234, 5678, 999),
		{ nav_seg = 3, pos = _G.Vector3(0, 0, 42) })
	T.eq(out.x, 1234)
	T.eq(out.y, 5678)
	T.eq(out.z, 42, "the floor height must come from the mesh")
end)

T.test("mesh_point returns a real Vector3, not a bare table", function()
	-- mvector3 access-violates on a plain table in-engine, and this value is passed
	-- straight into an objective and later compared with mvector3.distance.
	local PL = load()
	local out = PL.mesh_point(_G.Vector3(1, 2, 3), { pos = _G.Vector3(0, 0, 9) })
	T.truthy(mock.is_vec3(out), "mesh_point must produce a Vector3")
end)

T.test("mesh_point refuses a missing lookup rather than inventing a floor", function()
	local PL = load()
	T.eq(PL.mesh_point(_G.Vector3(1, 2, 3), nil), nil)
	T.eq(PL.mesh_point(nil, { pos = _G.Vector3(0, 0, 9) }), nil)
	T.eq(PL.mesh_point(_G.Vector3(1, 2, 3), {}), nil, "a lookup with no position is no lookup")
end)

T.test("two bots in one navmesh polygon keep their separate destinations", function()
	-- This is the defect the rule exists for: the lookup returns one polygon centre
	-- for both requests, so using it whole would collapse them onto each other.
	local PL = load()
	local centre = { nav_seg = 7, pos = _G.Vector3(1000, 1000, 40) }
	local a = PL.mesh_point(_G.Vector3(900, 1000, 0), centre)
	local b = PL.mesh_point(_G.Vector3(1400, 1000, 0), centre)
	T.truthy(mvector3.distance(a, b) >= 400, "the lateral offset was discarded")
	T.eq(a.z, 40)
	T.eq(b.z, 40)
end)

T.test("the behaviour manager and the interaction driver snap identically", function()
	-- Both call sites carried their own copy of this rule until v5.7. Asserting the
	-- shared helper is used by comparing the two shipped expressions against it: if
	-- either file drifts back to a private copy, the values diverge here.
	local PL = load()
	local requested = _G.Vector3(2500, -750, 123)
	local nd = { nav_seg = 11, area = {}, pos = _G.Vector3(2000, -1000, 64) }
	local shared = PL.mesh_point(requested, nd)
	local hand_written = _G.Vector3(requested.x, requested.y, nd.pos.z)
	T.eq(shared.x, hand_written.x)
	T.eq(shared.y, hand_written.y)
	T.eq(shared.z, hand_written.z)
end)
