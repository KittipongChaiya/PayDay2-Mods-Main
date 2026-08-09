-- world/geometry.lua -- pure vector maths on plain {x,y,z} records.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine()
	mock.fresh()
	mock.load("core/util.lua")
	return mock.load("world/geometry.lua")
end

local function p(x, y, z) return { x = x, y = y, z = z or 0 } end

T.test("dist measures straight-line distance", function()
	local G = fresh()
	T.near(G.dist(p(0, 0, 0), p(3, 4, 0)), 5)
	T.near(G.dist(p(0, 0, 0), p(0, 0, 7)), 7)
end)

T.test("dist_sq avoids the square root but orders the same way", function()
	local G = fresh()
	T.near(G.dist_sq(p(0, 0, 0), p(3, 4, 0)), 25)
	T.truthy(G.dist_sq(p(0, 0, 0), p(1, 0, 0)) < G.dist_sq(p(0, 0, 0), p(2, 0, 0)))
end)

T.test("flat_dist ignores height", function()
	local G = fresh()
	-- A cop one floor up is not "far away" for the purpose of who is near whom.
	T.near(G.flat_dist(p(0, 0, 0), p(3, 4, 900)), 5)
end)

T.test("distance functions treat a missing point as infinitely far", function()
	local G = fresh()
	T.eq(G.dist(nil, p(0, 0, 0)), math.huge, "a missing position must never look close")
	T.eq(G.dist_sq(p(0, 0, 0), nil), math.huge)
end)

T.test("to_point reads a Vector3 into a plain record exactly once", function()
	local G = fresh()
	local v = _G.Vector3(1, 2, 3)
	local pt = G.to_point(v)
	T.eq(pt.x, 1)
	T.eq(pt.y, 2)
	T.eq(pt.z, 3)
	T.falsy(mock.is_vec3(pt), "downstream maths works on plain tables, not engine userdata")
end)

T.test("to_point of nil is nil", function()
	local G = fresh()
	T.eq(G.to_point(nil), nil)
end)
