-- Auto Loot Bots :: unit tests for the danger authority (v5.7)
--
-- Two things are being defended here.
--
-- FIRST, the authority answers correctly and never raises. Every consumer in the
-- mod now asks these questions, and a danger query that throws inside a
-- pcall-guarded tick shows up as a subsystem silently doing nothing forever.
--
-- SECOND -- and this is the reason the file is as long as it is -- the readings
-- must be NUMERICALLY IDENTICAL to what v5.6 produced at every call site that
-- moved. Consolidating five scattered danger lookups into one module is only a
-- refactor if the numbers come out the same; if they shift, it is a behaviour
-- change wearing a refactor's clothes, and the thing that would shift is when bots
-- decide a spot is too hot to stand in.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("intel/danger.lua")
	return _G.AutoLootBots
end

local function P(x, y, z) return _G.Vector3(x, y or 0, z or 0) end

-- A stand-in threat manager with the same query surface as the real one.
local function fake_threat(ALB, opts)
	opts = opts or {}
	ALB.threat = {
		_level = opts.level or "safe",
		_intensity = opts.intensity or 0,
		danger_at = function(_self, pos) return (opts.danger_fn or function() return 0 end)(pos) end,
		level = function(self) return self._level end,
		intensity = function(self) return self._intensity end,
		enemies = function() return opts.enemies or {} end,
		specials = function() return opts.specials or {} end,
	}
	return ALB.threat
end

local function fake_influence(ALB, opts)
	opts = opts or {}
	ALB.influence = {
		danger_at = function(_self, pos) return (opts.danger_fn or function() return 0 end)(pos) end,
		predicted_danger_at = function(_self, pos) return (opts.predicted_fn or function() return 0 end)(pos) end,
		friendly_at = function(_self, pos) return (opts.friendly_fn or function() return 0 end)(pos) end,
		tension_at = function(_self, pos) return (opts.tension_fn or function() return 0 end)(pos) end,
		advantage_at = function(_self, pos) return (opts.advantage_fn or function() return 0 end)(pos) end,
	}
	return ALB.influence
end

--============================================================================
-- the pure ladder
--============================================================================

T.test("classify maps a score onto the level ladder", function()
	local ALB = load()
	local th = { low = 2, medium = 8, high = 16 }
	T.eq(ALB.danger.classify(0, th), "safe")
	T.eq(ALB.danger.classify(1.9, th), "safe")
	T.eq(ALB.danger.classify(2, th), "low")
	T.eq(ALB.danger.classify(7.9, th), "low")
	T.eq(ALB.danger.classify(8, th), "medium")
	T.eq(ALB.danger.classify(15.9, th), "medium")
	T.eq(ALB.danger.classify(16, th), "high")
	T.eq(ALB.danger.classify(1000, th), "high")
end)

T.test("classify tolerates missing thresholds and a missing score", function()
	local ALB = load()
	T.eq(ALB.danger.classify(100, {}), "safe", "no thresholds means nothing is dangerous")
	T.eq(ALB.danger.classify(nil, { low = 1 }), "safe")
	T.eq(ALB.danger.classify(5, nil), "safe")
end)

T.test("classify reproduces the v5.6 threat ladder exactly", function()
	-- The old implementation lived in managers/threat.lua. Reproduced inline here so
	-- the comparison is against the code that shipped, not against this module.
	local ALB = load()
	local function v56_classify(score, th)
		th = th or {}
		if th.high and score >= th.high then return "high" end
		if th.medium and score >= th.medium then return "medium" end
		if th.low and score >= th.low then return "low" end
		return "safe"
	end
	local th = { low = 2, medium = 8, high = 16 }
	for score = 0, 200 do
		local s = score / 10
		T.eq(ALB.danger.classify(s, th), v56_classify(s, th),
			"ladder diverged from v5.6 at score " .. s)
	end
end)

T.test("is_elevated is true only for medium and high", function()
	local ALB = load()
	T.falsy(ALB.danger.is_elevated("safe"))
	T.falsy(ALB.danger.is_elevated("low"))
	T.truthy(ALB.danger.is_elevated("medium"))
	T.truthy(ALB.danger.is_elevated("high"))
	T.falsy(ALB.danger.is_elevated(nil), "an unknown level is not elevated")
end)

T.test("safest returns the least-dangerous point and its score", function()
	local ALB = load()
	local pts = { P(0), P(100), P(200) }
	local best, score = ALB.danger.safest(pts, function(p) return p.x end)
	T.eq(best.x, 0)
	T.eq(score, 0)
end)

T.test("safest returns nil for an empty set", function()
	local ALB = load()
	T.eq(ALB.danger.safest({}, function() return 0 end), nil)
	T.eq(ALB.danger.safest(nil, function() return 0 end), nil)
end)

--============================================================================
-- the two questions
--============================================================================

T.test("at reads the instantaneous map", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function(p) return p.x / 100 end })
	T.eq(ALB.danger.at(P(250)), 2.5)
end)

T.test("at does NOT fall back to the influence map", function()
	-- Deliberate: the influence map's hostile layer is built from the threat
	-- snapshot, so falling back to it would be falling back onto the same
	-- emptiness while looking like a second opinion.
	local ALB = load()
	fake_influence(ALB, { danger_fn = function() return 99 end })
	T.eq(ALB.danger.at(P(0)), 0, "at() must not read the influence map")
end)

T.test("sustained_at prefers the influence map", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function() return 1 end })
	fake_influence(ALB, { danger_fn = function() return 7 end })
	T.eq(ALB.danger.sustained_at(P(0)), 7)
end)

T.test("sustained_at falls back to the threat snapshot", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function() return 3 end })
	T.eq(ALB.danger.sustained_at(P(0)), 3, "with no influence map, use the raw snapshot")
end)

T.test("sustained_at reproduces the v5.6 intent fallback chain", function()
	-- intent.lua carried this chain privately: influence first, then threat, then 0.
	local ALB = load()
	local cases = {
		{ inf = 7, thr = 3, want = 7 },
		{ inf = nil, thr = 3, want = 3 },
		{ inf = nil, thr = nil, want = 0 },
	}
	for _, case in ipairs(cases) do
		load()
		local A = _G.AutoLootBots
		if case.thr then fake_threat(A, { danger_fn = function() return case.thr end }) end
		if case.inf then fake_influence(A, { danger_fn = function() return case.inf end }) end
		T.eq(A.danger.sustained_at(P(0)), case.want)
	end
end)

T.test("predicted_at reads only the predicted layer and never substitutes the present", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function() return 5 end })
	T.eq(ALB.danger.predicted_at(P(0)), 0, "no influence map means no prediction, not the present")
	fake_influence(ALB, { predicted_fn = function() return 4 end })
	T.eq(ALB.danger.predicted_at(P(0)), 4)
end)

T.test("is_hot compares the instantaneous reading against the medium band", function()
	local ALB = load()
	ALB.C = { threat_danger = { low = 0.5, medium = 1.5, high = 3.0 } }
	fake_threat(ALB, { danger_fn = function(p) return p.x end })
	T.falsy(ALB.danger.is_hot(P(1.4)))
	T.truthy(ALB.danger.is_hot(P(1.5)), "the band is inclusive, as v5.6's was")
	T.truthy(ALB.danger.is_hot(P(9)))
end)

T.test("is_hot honours an explicit threshold", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function() return 2 end })
	T.truthy(ALB.danger.is_hot(P(0), 1))
	T.falsy(ALB.danger.is_hot(P(0), 3))
end)

T.test("is_hot reproduces the v5.6 threat:is_dangerous default", function()
	local ALB = load()
	ALB.C = { threat_danger = { low = 0.5, medium = 1.5, high = 3.0 } }
	local function v56_is_dangerous(danger, threshold)
		local th = threshold
		if th == nil then
			th = (ALB.C and ALB.C.threat_danger and ALB.C.threat_danger.medium) or 1.5
		end
		return danger >= th
	end
	for i = 0, 50 do
		local d = i / 10
		fake_threat(ALB, { danger_fn = function() return d end })
		T.eq(ALB.danger.is_hot(P(0)), v56_is_dangerous(d),
			"is_hot diverged from v5.6 is_dangerous at danger " .. d)
	end
end)

--============================================================================
-- level and intensity
--============================================================================

T.test("level and intensity forward to the threat manager", function()
	local ALB = load()
	fake_threat(ALB, { level = "medium", intensity = 9 })
	T.eq(ALB.danger.level(), "medium")
	T.eq(ALB.danger.intensity(), 9)
	T.truthy(ALB.danger.elevated())
end)

T.test("elevated reproduces the v5.6 combat gate for every level", function()
	-- behaviors/combat.lua gated on `combat.is_elevated(threat:level())`. Same
	-- answer for every level, or idle bots start reacting to calm heists.
	local ALB = load()
	for _, case in ipairs({
		{ level = "safe", want = false }, { level = "low", want = false },
		{ level = "medium", want = true }, { level = "high", want = true },
	}) do
		fake_threat(ALB, { level = case.level })
		T.eq(ALB.danger.elevated(), case.want, "level " .. case.level)
	end
end)

--============================================================================
-- failing safe
--============================================================================

T.test("every query reads safe with no maps at all", function()
	local ALB = load()
	T.eq(ALB.danger.level(), "safe")
	T.eq(ALB.danger.intensity(), 0)
	T.falsy(ALB.danger.elevated())
	T.eq(ALB.danger.at(P(0)), 0)
	T.eq(ALB.danger.sustained_at(P(0)), 0)
	T.eq(ALB.danger.predicted_at(P(0)), 0)
	T.eq(ALB.danger.friendly_at(P(0)), 0)
	T.eq(ALB.danger.tension_at(P(0)), 0)
	T.eq(ALB.danger.advantage_at(P(0)), 0)
	T.eq(#ALB.danger.enemies(), 0)
	T.eq(#ALB.danger.specials(), 0)
	T.falsy(ALB.danger.is_hot(P(0)))
end)

T.test("a throwing map never propagates", function()
	local ALB = load()
	local boom = function() error("sensor exploded") end
	ALB.threat = {
		danger_at = boom, level = boom, intensity = boom,
		enemies = boom, specials = boom,
	}
	ALB.influence = {
		danger_at = boom, predicted_danger_at = boom,
		friendly_at = boom, tension_at = boom, advantage_at = boom,
	}
	T.eq(ALB.danger.level(), "safe")
	T.eq(ALB.danger.intensity(), 0)
	T.eq(ALB.danger.at(P(0)), 0)
	T.eq(ALB.danger.sustained_at(P(0)), 0)
	T.eq(ALB.danger.predicted_at(P(0)), 0)
	T.eq(ALB.danger.advantage_at(P(0)), 0)
	T.eq(#ALB.danger.enemies(), 0)
end)

T.test("a map returning the wrong type reads safe", function()
	-- A sensor that hands back a string instead of a number would otherwise
	-- propagate into arithmetic several layers away from the mistake.
	local ALB = load()
	ALB.threat = {
		danger_at = function() return "hot" end,
		level = function() return 7 end,
		intensity = function() return {} end,
	}
	T.eq(ALB.danger.at(P(0)), 0)
	T.eq(ALB.danger.level(), "safe")
	T.eq(ALB.danger.intensity(), 0)
end)

T.test("a nil position is answered, not raised", function()
	local ALB = load()
	fake_threat(ALB, { danger_fn = function(p) return p.x end })
	T.eq(ALB.danger.at(nil), 0)
	T.eq(ALB.danger.sustained_at(nil), 0)
	T.eq(ALB.danger.predicted_at(nil), 0)
	T.falsy(ALB.danger.is_hot(nil))
end)

--============================================================================
-- provider services
--============================================================================

T.test("the friendly, tension and advantage layers forward to the influence map", function()
	local ALB = load()
	fake_influence(ALB, {
		friendly_fn = function() return 2 end,
		tension_fn = function() return 3 end,
		advantage_fn = function() return -4 end,
	})
	T.eq(ALB.danger.friendly_at(P(0)), 2)
	T.eq(ALB.danger.tension_at(P(0)), 3)
	T.eq(ALB.danger.advantage_at(P(0)), -4)
end)

T.test("clear states the caller's assumption when visibility is unavailable", function()
	-- Unknown is a real answer -- the raycast budget is finite -- so the caller has
	-- to say which way it wants to be wrong, and that must survive the map missing.
	local ALB = load()
	T.truthy(ALB.danger.clear(P(0), P(1), true))
	T.falsy(ALB.danger.clear(P(0), P(1), false))
end)

T.test("clear forwards to the visibility layer when present", function()
	local ALB = load()
	local seen = nil
	ALB.visibility = {
		clear = function(_self, _a, _b, assume) seen = assume; return true end,
	}
	T.truthy(ALB.danger.clear(P(0), P(1), false))
	T.eq(seen, false, "the caller's assumption must be passed through")
end)

T.test("clear falls back to the assumption when visibility throws", function()
	local ALB = load()
	ALB.visibility = { clear = function() error("raycast blew up") end }
	T.truthy(ALB.danger.clear(P(0), P(1), true))
	T.falsy(ALB.danger.clear(P(0), P(1), false))
end)

T.test("enemies and specials pass the snapshot through", function()
	local ALB = load()
	fake_threat(ALB, {
		enemies = { { pos = P(0), type = "tank", key = "k1" } },
		specials = { { pos = P(0), type = "tank" } },
	})
	T.eq(#ALB.danger.enemies(), 1)
	T.eq(ALB.danger.enemies()[1].key, "k1")
	T.eq(#ALB.danger.specials(), 1)
end)

T.test("describe produces one readable line", function()
	local ALB = load()
	fake_threat(ALB, { level = "high", intensity = 21 })
	local line = ALB.danger.describe()
	T.truthy(line:find("high"), "the level should be named: " .. line)
	T.truthy(line:find("21"), "the intensity should be named: " .. line)
end)
