-- Auto Loot Bots :: unit tests for the influence map (v5 situational awareness)
--
-- The influence map is what turns v4's instantaneous "how many enemies are near
-- this point" into something a planner can reason with: danger that persists a
-- moment after the shooting stops, danger that is anticipated a moment before an
-- enemy arrives, and a friendly layer so "contested" is distinguishable from
-- "hostile-held". These tests pin the temporal behaviour, because that is the
-- part a snapshot-based reading cannot express.
--
-- Note the deliberate absence of mvector3 here: every helper does its own
-- component math, so the map works with Vector3 userdata in-engine AND with plain
-- {x,y,z} tables in tests, and cannot access-violate on either.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("intel/influence.lua")
	return _G.AutoLootBots
end

local function src(x, y, w, key)
	return { x = x, y = y or 0, z = 0, weight = w or 1, key = key }
end

local function P(x, y) return { x = x, y = y or 0, z = 0 } end

local OPTS = { size = 500, radius = 2000 }

--== the grid ================================================================

T.test("cell_key buckets nearby points together and distant ones apart", function()
	local ALB = load()
	local INF = ALB.influence
	T.eq(INF.cell_key(10, 10, 0, 500), INF.cell_key(490, 490, 0, 500))
	T.falsy(INF.cell_key(10, 10, 0, 500) == INF.cell_key(600, 10, 0, 500))
end)

T.test("cell_key separates floors so a map with stacked levels is not conflated", function()
	local ALB = load()
	local INF = ALB.influence
	T.falsy(INF.cell_key(0, 0, 0, 500) == INF.cell_key(0, 0, 900, 500))
end)

T.test("cell_key handles negative coordinates without collapsing them", function()
	local ALB = load()
	local INF = ALB.influence
	T.falsy(INF.cell_key(-100, 0, 0, 500) == INF.cell_key(100, 0, 0, 500))
end)

--== stamping ================================================================

T.test("stamp aggregates source weight per cell", function()
	local ALB = load()
	local field = ALB.influence.stamp({ src(0, 0, 1), src(100, 100, 2), src(5000, 0, 4) }, 500)
	local key = ALB.influence.cell_key(0, 0, 0, 500)
	T.eq(field[key].w, 3, "two co-located sources must sum")
	T.eq(field[key].n, 2)
	local far = ALB.influence.cell_key(5000, 0, 0, 500)
	T.eq(field[far].w, 4)
end)

T.test("stamp records a representative position per cell", function()
	local ALB = load()
	local field = ALB.influence.stamp({ src(100, 0, 1), src(300, 0, 1) }, 500)
	local c = field[ALB.influence.cell_key(0, 0, 0, 500)]
	T.eq(c.x, 200, "the cell position is the mean of its sources")
end)

T.test("stamp of nothing is an empty field, not nil", function()
	local ALB = load()
	local field = ALB.influence.stamp({}, 500)
	T.truthy(field)
	T.eq(next(field), nil)
end)

--== sampling ================================================================

T.test("sample falls off linearly and is zero past the radius", function()
	local ALB = load()
	local INF = ALB.influence
	local field = INF.stamp({ src(0, 0, 1) }, 500)
	T.near(INF.sample(field, P(0, 0), OPTS), 1.0, 1e-9)
	T.near(INF.sample(field, P(1000, 0), OPTS), 0.5, 1e-9)
	T.eq(INF.sample(field, P(3000, 0), OPTS), 0)
end)

T.test("sample sums every contributing cell", function()
	local ALB = load()
	local INF = ALB.influence
	local field = INF.stamp({ src(0, 0, 1), src(1000, 0, 1) }, 500)
	-- 1.0 from the local cell + 0.5 from the one 1000 away
	T.near(INF.sample(field, P(0, 0), OPTS), 1.5, 1e-9)
end)

T.test("sample of an empty field is zero", function()
	local ALB = load()
	T.eq(ALB.influence.sample({}, P(0, 0), OPTS), 0)
end)

--== temporal behaviour: this is the point of the layer =======================

T.test("blend moves a cell toward its new value rather than snapping to it", function()
	local ALB = load()
	local INF = ALB.influence
	local prev = INF.stamp({ src(0, 0, 10) }, 500)
	local cur = INF.stamp({ src(0, 0, 20) }, 500)
	local out = INF.blend(prev, cur, { alpha = 0.5, dt = 0, half_life = 4 })
	local key = INF.cell_key(0, 0, 0, 500)
	T.near(out[key].w, 15, 1e-9, "half way from 10 to 20")
end)

T.test("blend introduces an unseen cell at its full value", function()
	local ALB = load()
	local INF = ALB.influence
	local cur = INF.stamp({ src(0, 0, 8) }, 500)
	local out = INF.blend({}, cur, { alpha = 0.5, dt = 0, half_life = 4 })
	T.near(out[INF.cell_key(0, 0, 0, 500)].w, 8, 1e-9,
		"a new threat must register immediately, not fade in")
end)

T.test("a cell no longer seen decays rather than vanishing", function()
	local ALB = load()
	local INF = ALB.influence
	local prev = INF.stamp({ src(0, 0, 8) }, 500)
	local out = INF.blend(prev, {}, { alpha = 0.5, dt = 4, half_life = 4 })
	T.near(out[INF.cell_key(0, 0, 0, 500)].w, 4, 1e-9, "one half-life = half the value")
end)

T.test("a decayed cell is dropped once it falls below the epsilon", function()
	local ALB = load()
	local INF = ALB.influence
	local prev = INF.stamp({ src(0, 0, 1) }, 500)
	local out = INF.blend(prev, {}, { alpha = 0.5, dt = 40, half_life = 1, epsilon = 0.05 })
	T.eq(next(out), nil, "the field must not accumulate dead cells forever")
end)

T.test("blend keeps the field bounded by max_cells", function()
	-- An unbounded field would grow with every place a fight ever happened, which
	-- on a long heist is a memory leak with extra steps.
	local ALB = load()
	local INF = ALB.influence
	local sources = {}
	for i = 1, 200 do sources[i] = src(i * 1000, 0, i) end
	local out = INF.blend({}, INF.stamp(sources, 500),
		{ alpha = 1, dt = 0, half_life = 4, max_cells = 20 })
	local n = 0
	for _ in pairs(out) do n = n + 1 end
	T.eq(n, 20)
end)

T.test("bounding keeps the most dangerous cells, not arbitrary ones", function()
	local ALB = load()
	local INF = ALB.influence
	local sources = {}
	for i = 1, 50 do sources[i] = src(i * 1000, 0, i) end   -- weight grows with i
	local out = INF.blend({}, INF.stamp(sources, 500),
		{ alpha = 1, dt = 0, half_life = 4, max_cells = 5 })
	local min_kept = math.huge
	for _, c in pairs(out) do min_kept = math.min(min_kept, c.w) end
	T.truthy(min_kept >= 46, "the five heaviest are 46..50, got a minimum of " .. min_kept)
end)

--== prediction ==============================================================

T.test("update_tracks derives a velocity from two observations", function()
	local ALB = load()
	local INF = ALB.influence
	local tracks = INF.update_tracks({}, { src(0, 0, 1, "a") }, 0.5)
	T.eq(tracks.a.vx, 0, "a first sighting has no velocity yet")
	tracks = INF.update_tracks(tracks, { src(500, 0, 1, "a") }, 0.5)
	T.near(tracks.a.vx, 1000, 1e-9, "500 units in 0.5s = 1000/s")
end)

T.test("update_tracks forgets sources that are no longer present", function()
	local ALB = load()
	local INF = ALB.influence
	local tracks = INF.update_tracks({}, { src(0, 0, 1, "a"), src(0, 0, 1, "b") }, 0.5)
	tracks = INF.update_tracks(tracks, { src(0, 0, 1, "a") }, 0.5)
	T.truthy(tracks.a)
	T.falsy(tracks.b, "a dead enemy must not haunt the map")
end)

T.test("update_tracks ignores a zero or absurd dt", function()
	local ALB = load()
	local INF = ALB.influence
	local tracks = INF.update_tracks({}, { src(0, 0, 1, "a") }, 0.5)
	tracks = INF.update_tracks(tracks, { src(500, 0, 1, "a") }, 0)
	T.eq(tracks.a.vx, 0, "dt=0 must not divide by zero")
	tracks = INF.update_tracks(tracks, { src(9000, 0, 1, "a") }, 60)
	T.eq(tracks.a.vx, 0, "a pause/load gap is not movement")
end)

T.test("predict moves a source along its velocity by the horizon", function()
	local ALB = load()
	local INF = ALB.influence
	local tracks = { a = { vx = 400, vy = 0, vz = 0 } }
	local out = INF.predict({ src(0, 0, 3, "a") }, tracks, 2)
	T.eq(out[1].x, 800)
	T.eq(out[1].weight, 3, "prediction moves a source, it does not reweight it")
end)

T.test("predict leaves an untracked source where it is", function()
	local ALB = load()
	local out = ALB.influence.predict({ src(100, 0, 1, "unknown") }, {}, 2)
	T.eq(out[1].x, 100)
end)

--== hostile vs friendly =====================================================

T.test("contested is high only where both sides are present", function()
	local ALB = load()
	local INF = ALB.influence
	local hostile = INF.stamp({ src(0, 0, 2) }, 500)
	local friendly = INF.stamp({ src(0, 0, 2) }, 500)
	local lone = INF.stamp({ src(9000, 0, 2) }, 500)
	T.truthy(INF.contested(hostile, friendly, P(0, 0), OPTS) > 0)
	T.eq(INF.contested(hostile, lone, P(0, 0), OPTS), 0,
		"hostile-held ground is not contested")
end)

T.test("advantage is positive where friendlies dominate and negative where enemies do", function()
	local ALB = load()
	local INF = ALB.influence
	local hostile = INF.stamp({ src(0, 0, 5) }, 500)
	local friendly = INF.stamp({ src(0, 0, 1) }, 500)
	T.truthy(INF.advantage(hostile, friendly, P(0, 0), OPTS) < 0)
	T.truthy(INF.advantage(friendly, hostile, P(0, 0), OPTS) > 0)
end)

--== manager =================================================================

local function with_threat(ALB, enemies)
	ALB.threat = {
		enemies = function() return enemies end,
		special_weight = function(t) return t == "tank" and 5 or 1 end,
	}
end

local function enemy(x, y, ttype, key)
	return { pos = { x = x, y = y or 0, z = 0 }, type = ttype or "cop", key = key }
end

T.test("tick builds a hostile field from the threat manager's enemies", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "tank", "a") })
	ALB.influence:tick(1)
	T.truthy(ALB.influence:danger_at(P(0, 0)) > 0)
	T.eq(ALB.influence:danger_at(P(9000, 0)), 0)
end)

T.test("tick publishes the field to the blackboard", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "cop", "a") })
	ALB.influence:tick(1)
	local fact = ALB.blackboard:get("influence")
	T.truthy(fact, "downstream layers read the map through the blackboard")
	T.eq(fact.t, 1)
end)

T.test("tick is throttled and does not rebuild every scan", function()
	local ALB = load()
	local calls = 0
	ALB.threat = {
		enemies = function() calls = calls + 1; return {} end,
		special_weight = function() return 1 end,
	}
	ALB.influence:tick(0)
	ALB.influence:tick(0.1)
	ALB.influence:tick(0.2)
	T.eq(calls, 1, "rebuilds must respect influence_interval")
	ALB.influence:tick(10)
	T.eq(calls, 2)
end)

T.test("danger persists for a moment after the enemies are gone", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "tank", "a") })
	ALB.influence:tick(0)
	local hot = ALB.influence:danger_at(P(0, 0))
	T.truthy(hot > 0)
	with_threat(ALB, {})
	ALB.influence:tick(1)
	local after = ALB.influence:danger_at(P(0, 0))
	T.truthy(after > 0, "an area does not become safe the instant the last enemy dies")
	T.truthy(after < hot, "...but it must be fading")
end)

T.test("predicted danger leads a moving enemy", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "cop", "a") })
	ALB.influence:tick(0)
	with_threat(ALB, { enemy(1000, 0, "cop", "a") })   -- moving +x
	ALB.influence:tick(1)
	local ahead = ALB.influence:predicted_danger_at(P(2000, 0))
	local behind = ALB.influence:predicted_danger_at(P(0, 0))
	T.truthy(ahead > behind, "the prediction must lead the target, not trail it")
end)

T.test("a disabled influence map reports zero and clears its fact", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "tank", "a") })
	ALB.influence:tick(0)
	T.truthy(ALB.blackboard:get("influence"))
	ALB.settings.influence_map = false
	ALB.influence:tick(1)
	T.falsy(ALB.blackboard:get("influence"))
	T.eq(ALB.influence:danger_at(P(0, 0)), 0)
end)

T.test("tick fails safe when the threat manager is absent", function()
	local ALB = load()
	ALB.threat = nil
	ALB.influence:tick(0)
	T.eq(ALB.influence:danger_at(P(0, 0)), 0)
end)

T.test("tick fails safe when the threat manager throws", function()
	local ALB = load()
	ALB.threat = { enemies = function() error("boom") end }
	ALB.influence:tick(0)
	T.eq(ALB.influence:danger_at(P(0, 0)), 0)
end)

T.test("on_stop clears the map so nothing leaks between heists", function()
	local ALB = load()
	with_threat(ALB, { enemy(0, 0, "tank", "a") })
	ALB.influence:tick(0)
	ALB.influence:on_stop()
	T.eq(ALB.influence:danger_at(P(0, 0)), 0)
	T.falsy(ALB.blackboard:get("influence"))
end)

T.test("the influence map registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "influence" then found = true end
	end
	T.truthy(found)
end)
