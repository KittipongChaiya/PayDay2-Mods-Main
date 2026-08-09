-- Dynamic Negotiation System :: unit tests for runtime/snapshot.lua
--
-- snapshot is the ONLY module allowed to read the live game. Everything it can
-- get wrong is a nil from an engine accessor, so the tests below remove one
-- accessor at a time and require the same answer every time: a valid snapshot
-- that is marked inert, never a throw and never a half-filled table.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")
mock.load("negotiation/weights.lua")
mock.load("negotiation/value.lua")
mock.load("runtime/snapshot.lua")

local DNS = _G.DynamicNegotiation
local SN = DNS.snapshot
local cfg = DNS.config.defaults()

-- `state = false` / `trade = false` mean "absent" -- spelled out with an explicit
-- nil check because the usual `a ~= nil and a or b` idiom collapses a false value
-- into the fallback, which would quietly hand these tests a live object instead.
local function opt(given, fallback)
	if given == nil then return fallback end
	if given == false then return nil end
	return given
end

local function env(t)
	t = t or {}
	return {
		state = opt(t.state, mock.group_ai_state(t.state_opts or {})),
		trade = opt(t.trade, mock.trade_manager(t.trade_opts or {})),
		registry = t.registry,
		spent = t.spent or 0,
		is_host = t.is_host ~= false,
		skirmish = t.skirmish or false,
	}
end

T.test("a live besiege state produces a usable, non-inert snapshot", function()
	local s = SN.build(env { state_opts = { hostages = 3, police_hostages = 1 } })
	T.falsy(s.inert)
	T.eq(s.counts.civilian, 2, "civilians are the headcount minus the police hostages")
	T.eq(s.counts.police, 1)
end)

T.test("the civilian count can never go negative if the engine reports more police than total", function()
	local s = SN.build(env { state_opts = { hostages = 1, police_hostages = 4 } })
	T.lte(0, s.counts.civilian)
end)

T.test("converted police are counted from the converted-enemy map", function()
	local s = SN.build(env { state_opts = { hostages = 2, converted = { k1 = {}, k2 = {} } } })
	T.eq(s.counts.converted, 2)
end)

T.test("custody comes from the trade queue", function()
	local s = SN.build(env {
		state_opts = { hostages = 2 },
		trade_opts = { queue = { { id = "a" }, { id = "b" } } },
	})
	T.eq(s.custody, 2)
end)

T.test("director state is carried through: assault number, downs and drama zone", function()
	local s = SN.build(env { state_opts = {
		hostages = 2, assault_number = 4, downs = 2, drama_zone = "high",
	} })
	T.eq(s.assault_number, 4)
	T.eq(s.downs, 2)
	T.eq(s.drama_zone, "high")
end)

T.test("difficulty is normalised into zero..one", function()
	local low = mock.group_ai_state { hostages = 2 }
	low._difficulty_value = 0
	local high = mock.group_ai_state { hostages = 2 }
	high._difficulty_value = 1

	T.eq(SN.build(env { state = low }).difficulty, 0)
	T.eq(SN.build(env { state = high }).difficulty, 1)
end)

T.test("an out-of-range difficulty is clamped rather than propagated", function()
	local st = mock.group_ai_state { hostages = 2 }
	st._difficulty_value = 47
	T.eq(SN.build(env { state = st }).difficulty, 1)
	st._difficulty_value = -5
	T.eq(SN.build(env { state = st }).difficulty, 0)
end)

T.test("an unreadable difficulty fails CLOSED, to the hardest setting", function()
	-- Difficulty scales relief DOWN, so a missing value must read as 1 (hardest =
	-- least relief). Defaulting it to 0 would pick difficulty_mul_low -- the maximum
	-- relief -- and hand a Death Sentence lobby full Normal-difficulty treatment.
	-- Every other optional read in the snapshot degrades toward less mod; this one
	-- used to be the single exception.
	local missing = mock.group_ai_state { hostages = 2 }
	missing._difficulty_value = nil
	T.eq(SN.build(env { state = missing }).difficulty, 1)

	local nan = mock.group_ai_state { hostages = 2 }
	nan._difficulty_value = 0 / 0
	T.eq(SN.build(env { state = nan }).difficulty, 1)

	-- A genuine zero is still a zero: the fallback must not swallow real data.
	local easiest = mock.group_ai_state { hostages = 2 }
	easiest._difficulty_value = 0
	T.eq(SN.build(env { state = easiest }).difficulty, 0)
end)

--============================================================================
-- the hostage registry (unit types)
--============================================================================

T.test("without a registry the snapshot declares no specials and relies on headcounts", function()
	local s = SN.build(env { state_opts = { hostages = 3, police_hostages = 2 } })
	T.eq(s.counts.specials, nil)
	T.eq(s.counts.police, 2)
end)

T.test("a registry contributes special unit types on top of the headcounts", function()
	local s = SN.build(env {
		state_opts = { hostages = 3, police_hostages = 2 },
		registry = {
			k1 = { police = true, tweak = "tank" },
			k2 = { police = true, tweak = "swat" },
			k3 = { police = false, tweak = nil },
		},
	})
	T.eq(s.counts.specials.tank, 1)
	T.eq(s.counts.specials.swat, 1)
end)

T.test("registry entries without a unit type are not reported as specials", function()
	local s = SN.build(env {
		state_opts = { hostages = 2, police_hostages = 2 },
		registry = { k1 = { police = true }, k2 = { police = true, tweak = "cop" } },
	})
	T.eq(s.counts.specials.cop, 1)
	T.eq(s.counts.specials[false], nil)
end)

T.test("a registry holding more entries than the engine reports cannot inflate the pool", function()
	-- Stale registry entries (a hostage that died without firing the hook) must not
	-- outvote the engine's own headcount.
	local s = SN.build(env {
		state_opts = { hostages = 1, police_hostages = 1 },
		registry = {
			k1 = { police = true, tweak = "tank" },
			k2 = { police = true, tweak = "tank" },
			k3 = { police = true, tweak = "tank" },
		},
	})
	local total = 0
	for _, n in pairs(s.counts.specials or {}) do total = total + n end
	T.lte(total, s.counts.police, "specials can never exceed the reported police hostages")
end)

--============================================================================
-- gating flags
--============================================================================

T.test("stealth is reported so the levers can stand down", function()
	T.truthy(SN.build(env { state_opts = { hostages = 3, whisper_mode = true } }).whisper)
	T.falsy(SN.build(env { state_opts = { hostages = 3 } }).whisper)
end)

T.test("hunt mode is reported -- there is nothing to negotiate in a hunt", function()
	T.truthy(SN.build(env { state_opts = { hostages = 3, hunt_mode = true } }).hunt)
end)

T.test("a mission-script-disabled assault is reported so the mod keeps its hands off", function()
	T.truthy(SN.build(env { state_opts = { hostages = 3, assault_disabled = true } }).assault_disabled)
	T.falsy(SN.build(env { state_opts = { hostages = 3 } }).assault_disabled)
end)

T.test("client and skirmish sessions are reported as inert", function()
	T.truthy(SN.build(env { state_opts = { hostages = 3 }, is_host = false }).inert)
	T.truthy(SN.build(env { state_opts = { hostages = 3 }, skirmish = true }).inert)
end)

T.test("spent leverage is carried in from the session", function()
	T.near(SN.build(env { state_opts = { hostages = 3 }, spent = 0.4 }).spent, 0.4)
end)

--============================================================================
-- degradation
--============================================================================

T.test("no group AI state at all yields an inert but complete snapshot", function()
	local s = SN.build(env { state = false })
	T.truthy(s.inert)
	T.eq(s.counts.civilian, 0)
	T.eq(s.counts.police, 0)
	T.eq(s.custody, 0)
	T.eq(DNS.value.evaluate(s, cfg), 0)
end)

T.test("a state missing the hostage accessor is inert, not a crash", function()
	local st = mock.group_ai_state { hostages = 5 }
	st.hostage_count = nil
	local s = SN.build(env { state = st })
	T.truthy(s.inert)
	T.eq(DNS.value.evaluate(s, cfg), 0)
end)

T.test("a state whose accessors throw is inert, not a crash", function()
	local st = mock.group_ai_state { hostages = 5 }
	st.hostage_count = function() error("engine said no") end
	local s = SN.build(env { state = st })
	T.truthy(s.inert)
end)

T.test("each optional accessor may go missing without losing the snapshot", function()
	for _, method in ipairs({ "police_hostage_count", "all_converted_enemies", "whisper_mode" }) do
		local st = mock.group_ai_state { hostages = 4 }
		st[method] = nil
		local s = SN.build(env { state = st })
		T.falsy(s.inert, method .. " is optional and must not make the snapshot inert")
		T.eq(s.counts.civilian + s.counts.police, 4)
	end
end)

T.test("a missing trade manager costs only the custody input", function()
	local s = SN.build(env { state_opts = { hostages = 4 }, trade = false })
	T.falsy(s.inert)
	T.eq(s.custody, 0)
end)

T.test("build tolerates a nil or malformed environment", function()
	for _, bad in ipairs({ "env", 7 }) do
		local s = SN.build(bad)
		T.truthy(s.inert)
		T.eq(DNS.value.evaluate(s, cfg), 0)
	end
	T.truthy(SN.build(nil).inert)
end)

T.test("every snapshot the builder returns is a valid input to the value function", function()
	local cases = {
		env { state = false },
		env { state_opts = { hostages = 0 } },
		env { state_opts = { hostages = 9, police_hostages = 3, assault_number = 3, downs = 2 } },
	}
	for i, e in ipairs(cases) do
		local v = DNS.value.evaluate(SN.build(e), cfg)
		T.truthy(DNS.util.is_finite(v), "case " .. i .. " produced a non-finite value")
		T.lte(0, v)
		T.lte(v, 1)
	end
end)
