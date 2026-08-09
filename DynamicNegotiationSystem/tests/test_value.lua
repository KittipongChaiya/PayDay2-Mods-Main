-- Dynamic Negotiation System :: unit tests for negotiation/value.lua
--
-- This is the mod's whole judgement in one function: snapshot -> V in [0,1].
-- The two properties the design depends on are pinned here first:
--   * V == 0 with no hostages, exactly, so the no-negotiation case is bit-identical
--     to vanilla;
--   * V saturates, so a huge hostage pool cannot stall a heist indefinitely.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("negotiation/weights.lua")
mock.load("negotiation/value.lua")

local DNS = _G.DynamicNegotiation
local V = DNS.value
local cfg = DNS.config.defaults()

-- A neutral snapshot: hostages present, nothing else applying pressure.
local function snap(t)
	t = t or {}
	return {
		inert = t.inert or false,
		counts = {
			civilian = t.civilian or 0,
			police = t.police or 0,
			converted = t.converted or 0,
			specials = t.specials or nil,
		},
		custody = t.custody or 0,
		crew_size = t.crew_size or 4,
		assault_number = t.assault_number or 1,
		downs = t.downs or 0,
		drama_zone = t.drama_zone or "low",
		difficulty = t.difficulty or 0,
		spent = t.spent or 0,
	}
end

T.test("no hostages means no leverage -- exactly zero, not merely small", function()
	T.eq(V.evaluate(snap(), cfg), 0)
end)

T.test("an inert snapshot yields zero regardless of hostages", function()
	T.eq(V.evaluate(snap { civilian = 10, inert = true }, cfg), 0)
end)

T.test("more hostages means more leverage", function()
	T.lt(V.evaluate(snap { civilian = 1 }, cfg), V.evaluate(snap { civilian = 4 }, cfg))
end)

T.test("leverage saturates -- four times the hostages is not four times the value", function()
	local few = V.evaluate(snap { civilian = 2 }, cfg)
	local many = V.evaluate(snap { civilian = 8 }, cfg)
	T.lt(few, many)
	T.lt(many, 4 * few, "a linear response would let a big pool stall the heist forever")
end)

T.test("leverage is bounded by one however large the pool", function()
	T.lte(V.evaluate(snap { civilian = 500, police = 500, custody = 4 }, cfg), 1)
end)

T.test("a crew member in custody raises leverage -- there is something to trade for", function()
	T.lt(V.evaluate(snap { civilian = 4 }, cfg), V.evaluate(snap { civilian = 4, custody = 1 }, cfg))
end)

T.test("custody demand saturates at a full crew rather than scaling without bound", function()
	local full = V.evaluate(snap { civilian = 4, custody = 4, crew_size = 4 }, cfg)
	local over = V.evaluate(snap { civilian = 4, custody = 9, crew_size = 4 }, cfg)
	T.near(full, over, 1e-9)
end)

T.test("leverage erodes as assaults accumulate", function()
	local first = V.evaluate(snap { civilian = 4, assault_number = 1 }, cfg)
	local fifth = V.evaluate(snap { civilian = 4, assault_number = 5 }, cfg)
	T.lt(fifth, first, "police patience must run out over a long heist")
end)

T.test("the first assault carries no accumulated fatigue", function()
	-- GroupAIStateBesiege increments _assault_number at the anticipation->build
	-- transition (groupaistatebesiege.lua:489), NOT in _begin_assault_task -- so when
	-- the anticipation lever decides, the counter already reads "assaults before this
	-- one", and 0 is genuinely the first assault. If fatigue is truly zero there, the
	-- decay rate cannot affect the result at all.
	local heavy = {}
	for k, v in pairs(cfg) do heavy[k] = v end
	heavy.per_assault_decay = 0.5

	T.near(V.evaluate(snap { civilian = 4, assault_number = 0 }, cfg),
		V.evaluate(snap { civilian = 4, assault_number = 0 }, heavy), 1e-9,
		"at assault_number 0 the per-assault decay must not matter")
end)

T.test("the second assault already carries exactly one decay step", function()
	-- Regression pin. Subtracting one from _assault_number here gave assaults one AND
	-- two identical zero fatigue, and under-fatigued every assault after them by a
	-- full step -- shipping a different curve than docs/TUNING.md documents.
	local first = V.evaluate(snap { civilian = 4, assault_number = 0 }, cfg)
	local second = V.evaluate(snap { civilian = 4, assault_number = 1 }, cfg)
	T.lt(second, first, "the second assault must not be as fresh as the first")

	-- and the step is the configured one, not a doubled or halved version of it
	local capital = first
	T.near(second, capital * (1 - cfg.per_assault_decay), 1e-9)
end)

T.test("downing crew during the assault erodes leverage", function()
	T.lt(V.evaluate(snap { civilian = 4, downs = 3 }, cfg),
		V.evaluate(snap { civilian = 4, downs = 0 }, cfg))
end)

T.test("fatigue is capped, so leverage never inverts into a negative", function()
	local v = V.evaluate(snap { civilian = 8, assault_number = 99, downs = 99 }, cfg)
	T.lte(0, v)
	T.lt(0, v, "the cap must leave some leverage, otherwise the cap does nothing")
end)

T.test("a high-drama firefight reduces leverage below a quiet stand-off", function()
	local quiet = V.evaluate(snap { civilian = 4, drama_zone = "low" }, cfg)
	local loud = V.evaluate(snap { civilian = 4, drama_zone = "high" }, cfg)
	T.lt(loud, quiet)
end)

T.test("an unrecognised drama zone is treated as neutral, not as zero", function()
	T.eq(V.evaluate(snap { civilian = 4, drama_zone = "sideways" }, cfg),
		V.evaluate(snap { civilian = 4, drama_zone = "low" }, cfg))
end)

T.test("higher difficulty grants less relief", function()
	T.lt(V.evaluate(snap { civilian = 4, difficulty = 1 }, cfg),
		V.evaluate(snap { civilian = 4, difficulty = 0 }, cfg))
end)

T.test("spent leverage is subtracted -- trading costs capital", function()
	local fresh = V.evaluate(snap { civilian = 4 }, cfg)
	local after = V.evaluate(snap { civilian = 4, spent = 0.3 }, cfg)
	T.near(after, math.max(0, fresh - 0.3), 1e-9)
end)

T.test("spending past the available capital floors at zero, never below", function()
	T.eq(V.evaluate(snap { civilian = 4, spent = 5 }, cfg), 0)
end)

T.test("a nil, malformed or NaN-bearing snapshot yields zero instead of poisoning the value", function()
	T.eq(V.evaluate(nil, cfg), 0)
	T.eq(V.evaluate("not a snapshot", cfg), 0)
	T.eq(V.evaluate(snap { civilian = 0 / 0 }, cfg), 0)
	T.eq(V.evaluate(snap { civilian = 4, custody = 0 / 0 }, cfg), V.evaluate(snap { civilian = 4 }, cfg))
	T.eq(V.evaluate(snap { civilian = 4 }, nil), 0, "no config means vanilla, not a crash")
end)

T.test("the result is always a finite number", function()
	local U = DNS.util
	T.truthy(U.is_finite(V.evaluate(snap { civilian = 7, police = 2, custody = 2 }, cfg)))
	T.truthy(U.is_finite(V.evaluate(snap {}, cfg)))
end)
