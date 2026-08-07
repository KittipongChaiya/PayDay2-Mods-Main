-- Auto Loot Bots :: unit tests for budgeted line-of-sight (v5 situational awareness)
--
-- The v5 plan is explicit that a map-wide visibility model is NOT affordable in
-- single-threaded Lua. What ships instead is a small number of real raycasts per
-- scan, cached, with a hard budget -- and, crucially, a THIRD answer: unknown.
--
-- The tests below exist mostly to defend that third answer. A layer that quietly
-- returns "clear" when it ran out of budget would be worse than having no
-- visibility at all, because a bot would walk into a sniper lane on the strength
-- of a check that never happened.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/capabilities.lua")
	mock.load("config.lua")
	mock.load("intel/visibility.lua")
	return _G.AutoLootBots
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end

-- Install a raycast world. `blocked` decides whether a given ray hits geometry;
-- `count` records how many real casts were performed.
local function raycasting(opts)
	opts = opts or {}
	local state = { casts = 0 }
	_G.World = {
		raycast = function(_, _, from, to)
			state.casts = state.casts + 1
			if opts.error_on_cast then error("raycast exploded") end
			if opts.blocked then return { position = to, unit = {} } end
			return nil
		end,
	}
	_G.managers = _G.managers or {}
	_G.managers.slot = { get_mask = function() return 1 end }
	return state
end

local function ready(ALB)
	ALB.capabilities:detect()
	ALB.visibility:tick(0)
	return ALB.visibility
end

--== the capability gate =====================================================

T.test("line of sight is unknown when the engine exposes no raycast", function()
	local ALB = load()
	_G.World = nil
	ready(ALB)
	T.eq(ALB.visibility:los(P(0, 0), P(1000, 0)), nil,
		"absent API must be unknown, never a confident answer")
end)

T.test("clear() makes the caller state its assumption about unknown", function()
	local ALB = load()
	_G.World = nil
	ready(ALB)
	T.eq(ALB.visibility:clear(P(0, 0), P(1000, 0), true), true)
	T.eq(ALB.visibility:clear(P(0, 0), P(1000, 0), false), false)
end)

T.test("the raycast capability is probed rather than assumed", function()
	local ALB = load()
	raycasting()
	ALB.capabilities:detect()
	T.truthy(ALB.capabilities:supported("raycast"))

	local ALB2 = load()
	_G.World = nil
	ALB2.capabilities:detect()
	T.falsy(ALB2.capabilities:supported("raycast"))
end)

--== the actual answer =======================================================

T.test("an unobstructed ray reports clear line of sight", function()
	local ALB = load()
	raycasting({ blocked = false })
	T.eq(ready(ALB):los(P(0, 0), P(1000, 0)), true)
end)

T.test("an obstructed ray reports blocked line of sight", function()
	local ALB = load()
	raycasting({ blocked = true })
	T.eq(ready(ALB):los(P(0, 0), P(1000, 0)), false)
end)

T.test("a throwing raycast is unknown, not blocked", function()
	local ALB = load()
	raycasting({ error_on_cast = true })
	T.eq(ready(ALB):los(P(0, 0), P(1000, 0)), nil)
end)

T.test("los with a missing endpoint is unknown", function()
	local ALB = load()
	raycasting()
	local VIS = ready(ALB)
	T.eq(VIS:los(nil, P(0, 0)), nil)
	T.eq(VIS:los(P(0, 0), nil), nil)
end)

--== the budget ==============================================================

T.test("the per-scan budget caps how many real casts are performed", function()
	local ALB = load()
	local state = raycasting()
	ALB.C.los_budget = 3
	local VIS = ready(ALB)
	for i = 1, 20 do VIS:los(P(0, 0), P(i * 5000, 0)) end
	T.eq(state.casts, 3, "the budget is a hard cap, not a suggestion")
end)

T.test("queries past the budget return unknown rather than a guess", function()
	local ALB = load()
	raycasting({ blocked = false })
	ALB.C.los_budget = 1
	local VIS = ready(ALB)
	T.eq(VIS:los(P(0, 0), P(5000, 0)), true)
	T.eq(VIS:los(P(0, 0), P(9000, 0)), nil,
		"exhausting the budget must degrade to unknown, never to clear")
end)

T.test("the budget refills on the next scan", function()
	local ALB = load()
	local state = raycasting()
	ALB.C.los_budget = 2
	local VIS = ready(ALB)
	for i = 1, 10 do VIS:los(P(0, 0), P(i * 5000, 0)) end
	T.eq(state.casts, 2)
	VIS:tick(1)
	for i = 11, 20 do VIS:los(P(0, 0), P(i * 5000, 0)) end
	T.eq(state.casts, 4)
end)

--== the cache ===============================================================

T.test("a repeated query is served from the cache without a second cast", function()
	local ALB = load()
	local state = raycasting({ blocked = false })
	local VIS = ready(ALB)
	T.eq(VIS:los(P(0, 0), P(1000, 0)), true)
	T.eq(VIS:los(P(0, 0), P(1000, 0)), true)
	T.eq(state.casts, 1)
end)

T.test("the cache is symmetric -- a to b is the same query as b to a", function()
	local ALB = load()
	local state = raycasting({ blocked = false })
	local VIS = ready(ALB)
	VIS:los(P(0, 0), P(1000, 0))
	VIS:los(P(1000, 0), P(0, 0))
	T.eq(state.casts, 1, "visibility is mutual; casting it twice is waste")
end)

T.test("nearby endpoints share a cache entry", function()
	local ALB = load()
	local state = raycasting({ blocked = false })
	local VIS = ready(ALB)
	VIS:los(P(0, 0), P(1000, 0))
	VIS:los(P(20, 0), P(1010, 0))    -- well inside one cache bucket
	T.eq(state.casts, 1)
end)

T.test("a cached answer expires and is re-cast", function()
	-- Geometry is static but units, doors and shutters are not, so a stale "clear"
	-- has a short shelf life.
	local ALB = load()
	local state = raycasting({ blocked = false })
	ALB.C.los_cache_ttl = 1.0
	local VIS = ready(ALB)
	VIS:los(P(0, 0), P(1000, 0))
	VIS:tick(0.5)
	VIS:los(P(0, 0), P(1000, 0))
	T.eq(state.casts, 1, "still fresh")
	VIS:tick(2.0)
	VIS:los(P(0, 0), P(1000, 0))
	T.eq(state.casts, 2, "expired, so re-cast")
end)

T.test("a cache hit does not consume budget", function()
	local ALB = load()
	local state = raycasting({ blocked = false })
	ALB.C.los_budget = 1
	local VIS = ready(ALB)
	T.eq(VIS:los(P(0, 0), P(1000, 0)), true)
	for _ = 1, 10 do T.eq(VIS:los(P(0, 0), P(1000, 0)), true) end
	T.eq(state.casts, 1, "the budget exists to cap casts, not answers")
end)

T.test("the cache is bounded so a long heist cannot grow it without limit", function()
	local ALB = load()
	raycasting({ blocked = false })
	ALB.C.los_budget = 10000
	ALB.C.los_cache_max = 16
	local VIS = ready(ALB)
	for i = 1, 200 do VIS:los(P(0, 0), P(i * 5000, 0)) end
	T.truthy(VIS:cache_size() <= 16, "cache grew to " .. VIS:cache_size())
end)

--== the module gate + lifecycle =============================================

T.test("a disabled visibility layer answers unknown and casts nothing", function()
	local ALB = load()
	local state = raycasting({ blocked = false })
	local VIS = ready(ALB)
	ALB.settings.los_sampling = false
	T.eq(VIS:los(P(0, 0), P(1000, 0)), nil)
	T.eq(state.casts, 0)
end)

T.test("stats report casts, hits and refusals for the diagnostics dump", function()
	local ALB = load()
	raycasting({ blocked = false })
	ALB.C.los_budget = 1
	local VIS = ready(ALB)
	VIS:los(P(0, 0), P(1000, 0))     -- a cast
	VIS:los(P(0, 0), P(1000, 0))     -- a hit
	VIS:los(P(0, 0), P(9000, 0))     -- refused: out of budget
	local s = VIS:stats()
	T.eq(s.casts, 1)
	T.eq(s.hits, 1)
	T.eq(s.refused, 1)
end)

T.test("on_stop clears the cache so nothing leaks between heists", function()
	local ALB = load()
	raycasting({ blocked = false })
	local VIS = ready(ALB)
	VIS:los(P(0, 0), P(1000, 0))
	T.truthy(VIS:cache_size() > 0)
	VIS:on_stop()
	T.eq(VIS:cache_size(), 0)
end)

T.test("visibility registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "visibility" then found = true end
	end
	T.truthy(found)
end)
