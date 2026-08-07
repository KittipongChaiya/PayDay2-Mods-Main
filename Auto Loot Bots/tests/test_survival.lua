-- Auto Loot Bots :: unit tests for survival (v5.7)
--
-- The pure primitives, then the two behaviours built on them. Every assertion
-- about `pick_cover` that shipped in tests/test_combat.lua is preserved here
-- against `retreat_point`: the function was renamed and re-homed because its old
-- name claimed something it never did, not because its behaviour changed.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("survival/safety.lua")
	return _G.AutoLootBots.survival
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end

--============================================================================
-- crew geometry
--============================================================================

T.test("crew_centre averages positions; nil for an empty set", function()
	local SV = load()
	local c = SV.crew_centre({ P(0, 0), P(100, 0), P(200, 0) })
	T.eq(c.x, 100)
	T.eq(c.y, 0)
	T.eq(SV.crew_centre({}), nil)
	T.eq(SV.crew_centre(nil), nil)
end)

T.test("crew_centre returns a real Vector3", function()
	local SV = load()
	T.truthy(mock.is_vec3(SV.crew_centre({ P(0), P(10) })))
end)

T.test("isolation measures distance from the crew centre", function()
	local SV = load()
	T.eq(SV.isolation(P(300), P(0)), 300)
end)

T.test("isolation is nil -- not zero -- when there is no centre", function()
	-- Zero would read as "standing right on top of the crew", which is the opposite
	-- of what an unknown centre means.
	local SV = load()
	T.eq(SV.isolation(P(0), nil), nil)
	T.eq(SV.isolation(nil, P(0)), nil)
end)

T.test("is_isolated compares against the threshold and fails safe", function()
	local SV = load()
	T.falsy(SV.is_isolated(P(2000), P(0), 2500))
	T.falsy(SV.is_isolated(P(2500), P(0), 2500), "the threshold itself is not isolated")
	T.truthy(SV.is_isolated(P(2501), P(0), 2500))
	T.falsy(SV.is_isolated(P(9999), nil, 2500), "no centre means no isolation claim")
end)

--============================================================================
-- emergency retreat
--============================================================================

T.test("retreat_point returns the least-dangerous point within reach of the anchor", function()
	local SV = load()
	local danger = function(p) return p.x end        -- danger grows with x
	local best = SV.retreat_point({ P(0, 0), P(100, 0), P(3000, 0) }, danger, P(0, 0),
		{ max_dist = 2000 })
	T.eq(best.x, 0)
end)

T.test("retreat_point excludes points beyond max_dist from the anchor", function()
	-- Danger FAVOURS the far point (lower score at higher x), so the only reason to
	-- reject P(3000,0) is the distance filter -- this isolates the exclusion branch.
	local SV = load()
	local danger = function(p) return 10000 - p.x end
	local best = SV.retreat_point({ P(3000, 0), P(1000, 0) }, danger, P(0, 0),
		{ max_dist = 2000 })
	T.eq(best.x, 1000)
end)

T.test("retreat_point breaks danger ties toward the closer point when weighted", function()
	local SV = load()
	local danger = function(_p) return 5 end          -- all equally dangerous
	local best = SV.retreat_point({ P(500, 0), P(100, 0) }, danger, P(0, 0),
		{ max_dist = 2000, proximity_weight = 1 })
	T.eq(best.x, 100)
end)

T.test("retreat_point returns nil when no candidate is within reach", function()
	local SV = load()
	T.eq(SV.retreat_point({ P(5000, 0) }, function() return 0 end, P(0, 0),
		{ max_dist = 2000 }), nil)
end)

T.test("retreat_point tolerates an empty candidate set", function()
	local SV = load()
	T.eq(SV.retreat_point({}, function() return 0 end, P(0, 0), {}), nil)
	T.eq(SV.retreat_point(nil, function() return 0 end, P(0, 0), {}), nil)
end)

T.test("retreat_point reports the winning score alongside the point", function()
	local SV = load()
	local _, score = SV.retreat_point({ P(10, 0) }, function() return 3 end, nil, {})
	T.eq(score, 3)
end)

T.test("is_safer is strict, so equal danger is not worth moving for", function()
	-- With equal danger everywhere, a non-strict test would have a bot relocate
	-- forever while never improving its position.
	local SV = load()
	T.truthy(SV.is_safer(5, 4))
	T.falsy(SV.is_safer(5, 5))
	T.falsy(SV.is_safer(5, 6))
end)

--============================================================================
-- the behaviours
--============================================================================

local function behaviours()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("intel/danger.lua")
	mock.load("nav/placement.lua")
	mock.load("survival/safety.lua")
	mock.load("managers/behavior.lua")
	mock.load("survival/behaviors.lua")
	return _G.AutoLootBots
end

local function crew_bot(name, x)
	local key = mock.opaque_key(name)
	local objective = nil
	local issued = {}
	return {
		_alive = true, _issued = issued,
		key = function() return key end,
		position = function() return _G.Vector3(x, 0, 0) end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function(_, o) issued[#issued + 1] = o; objective = o end,
			objective = function() return objective end,
		} end,
	}
end

local function with_nav(ALB, pos_fn)
	ALB.nav = { data_from_pos = function(pos)
		return { nav_seg = 1, area = {}, pos = (pos_fn and pos_fn(pos)) or pos }
	end }
	ALB.bots.current_objective = function(u)
		local ok, o = pcall(function() return u:brain():objective() end)
		return ok and o or nil
	end
end

T.test("the survival behaviours register under their v5.6 ids", function()
	-- The ids are the settings surface (`behavior_hold_cover`, `behavior_regroup`)
	-- and a player's saved choices are keyed on them, so the move must not rename.
	local ALB = behaviours()
	T.truthy(ALB.behavior._by_id.hold_cover, "hold_cover is missing")
	T.truthy(ALB.behavior._by_id.regroup, "regroup is missing")
end)

T.test("each survival behaviour declares the capability it serves", function()
	-- This is what lets an external combat AI replace retreat WITHOUT also
	-- switching off regrouping, and vice versa.
	local ALB = behaviours()
	T.eq(ALB.behavior._by_id.hold_cover.capability, "retreat")
	T.eq(ALB.behavior._by_id.regroup.capability, "regroup")
end)

T.test("hold_cover sends bots to distinct points and tells them to run", function()
	local ALB = behaviours()
	with_nav(ALB)
	local a, b, c = crew_bot("A", 0), crew_bot("B", 100), crew_bot("C", 200)
	local ctx = { now = 0, allies = { a, b, c }, players = {},
		world = { team = { bots = { a, b, c } } } }
	-- Both bots agree the safest place is where C is standing.
	local target = _G.Vector3(5000, 0, 0)
	local cover = ALB.behavior._by_id.hold_cover
	ctx._cover = { [a:key()] = target, [b:key()] = target }

	cover.act(a, ctx)
	cover.act(b, ctx)
	T.eq(#a._issued, 1)
	T.eq(#b._issued, 1)
	T.eq(a._issued[1].haste, "run", "survival repositioning must not slow-walk")
	local da = mvector3.distance(a._issued[1].pos, b._issued[1].pos)
	T.truthy(da > 100, "two bots must not be sent to the same spot (gap " .. da .. ")")
end)

T.test("a bot given the same cover point twice is not re-ordered", function()
	local ALB = behaviours()
	with_nav(ALB)
	local a, b = crew_bot("A", 0), crew_bot("B", 100)
	local ctx = { now = 0, allies = { a, b }, players = {},
		world = { team = { bots = { a, b } } } }
	local cover = ALB.behavior._by_id.hold_cover
	ctx._cover = { [a:key()] = _G.Vector3(5000, 0, 0) }

	ALB.behavior._now = 0
	cover.act(a, ctx)
	for i = 1, 8 do
		ALB.behavior._now = i * 0.4
		cover.act(a, ctx)
	end
	T.eq(#a._issued, 1, "re-ordering every scan is what made the bots stutter")
end)

T.test("three bots in one polygon end up at three separated points", function()
	-- The end-to-end case: same cover target, same navmesh polygon, and the crew
	-- must still come out with clear space between them.
	local ALB = behaviours()
	local centre = _G.Vector3(1000, 1000, 40)
	with_nav(ALB, function() return centre end)   -- everything snaps to one point
	local a, b, c = crew_bot("A", 0), crew_bot("B", 50), crew_bot("C", 100)
	local ctx = { now = 0, allies = { a, b, c }, players = {},
		world = { team = { bots = { a, b, c } } } }
	local cover = ALB.behavior._by_id.hold_cover
	local target = _G.Vector3(5000, 0, 0)
	ctx._cover = { [a:key()] = target, [b:key()] = target, [c:key()] = target }

	cover.act(a, ctx); cover.act(b, ctx); cover.act(c, ctx)
	local pts = { a._issued[1].pos, b._issued[1].pos, c._issued[1].pos }
	for i = 1, #pts do
		for j = i + 1, #pts do
			local d = mvector3.distance(pts[i], pts[j])
			T.truthy(d >= 250, "bots " .. i .. " and " .. j ..
				" are only " .. math.floor(d) .. " apart -- they block each other")
		end
	end
	for _, p in ipairs(pts) do
		T.eq(p.z, 40, "every destination must sit at the navmesh floor height")
	end
end)

T.test("a bot resolving twice in one scan keeps its own spot", function()
	local ALB = behaviours()
	with_nav(ALB)
	ALB.bots.current_objective = function() return nil end
	local a, b = crew_bot("A", 0), crew_bot("B", 50)
	local ctx = { now = 0, allies = { a, b }, players = {},
		world = { team = { bots = { a, b } } } }
	local cover = ALB.behavior._by_id.hold_cover
	ctx._cover = { [a:key()] = _G.Vector3(5000, 0, 0) }
	cover.act(a, ctx)
	local first = a._issued[1].pos
	ALB.behavior._issued = {}          -- force a re-issue, same scan context
	cover.act(a, ctx)
	local second = a._issued[2].pos
	T.eq(second.x, first.x, "a bot must not be pushed away from its own claim")
	T.eq(second.y, first.y)
end)

T.test("hold_cover scores zero where the bot is standing is already calm", function()
	local ALB = behaviours()
	with_nav(ALB)
	ALB.threat = { danger_at = function() return 0 end }
	local a = crew_bot("A", 0)
	local ctx = { now = 0, allies = { a }, players = {},
		world = { team = { bots = { a } } } }
	T.eq(ALB.behavior._by_id.hold_cover.utility(a, ctx), 0)
end)

T.test("hold_cover scores zero when nowhere nearby is safer", function()
	-- Relocating to somewhere just as dangerous spends time in the open for
	-- nothing, so the strict comparison in is_safer has to hold end to end.
	local ALB = behaviours()
	with_nav(ALB)
	ALB.threat = { danger_at = function() return 5 end }   -- uniformly dangerous
	local a, b = crew_bot("A", 0), crew_bot("B", 100)
	local ctx = { now = 0, allies = { a, b }, players = {},
		world = { team = { bots = { a, b } } } }
	T.eq(ALB.behavior._by_id.hold_cover.utility(a, ctx), 0)
end)

T.test("regroup ignores a bot that is already with the crew", function()
	local ALB = behaviours()
	with_nav(ALB)
	local a, b = crew_bot("A", 0), crew_bot("B", 100)
	local ctx = { now = 0, allies = { a, b }, players = {},
		world = { team = { bots = { a, b } } } }
	T.eq(ALB.behavior._by_id.regroup.utility(a, ctx), 0)
end)

T.test("regroup urgency grows with how far out the bot is", function()
	local ALB = behaviours()
	with_nav(ALB)
	local near, far = crew_bot("N", 3000), crew_bot("F", 9000)
	local anchor = crew_bot("A", 0)
	local ctx = { now = 0, allies = { anchor, near, far }, players = {},
		world = { team = { bots = { anchor, near, far } } } }
	local u_near = ALB.behavior._by_id.regroup.utility(near, ctx)
	local u_far = ALB.behavior._by_id.regroup.utility(far, ctx)
	T.truthy(u_far > u_near,
		"an isolated bot must want to regroup more (" .. u_far .. " vs " .. u_near .. ")")
end)

T.test("the survival behaviours stay silent while danger is not elevated", function()
	-- can_run is the gate that keeps a calm heist looking exactly as it did.
	local ALB = behaviours()
	with_nav(ALB)
	ALB.threat = { level = function() return "low" end }
	local a = crew_bot("A", 0)
	local ctx = { now = 0, loud = true, allies = { a }, players = {},
		world = { team = { bots = { a } } } }
	T.falsy(ALB.behavior._by_id.hold_cover.can_run(a, ctx))
	T.falsy(ALB.behavior._by_id.regroup.can_run(a, ctx))
	ALB.threat = { level = function() return "medium" end }
	T.truthy(ALB.behavior._by_id.hold_cover.can_run(a, ctx))
	T.truthy(ALB.behavior._by_id.regroup.can_run(a, ctx))
end)
