-- Civilian Intelligence :: the decision
--
-- Turns an appraisal and a personality into an INTENT: a set of adjustments to
-- decisions vanilla is about to make. Every field is a modifier, never a command --
-- that is what lets the mod extend civilian AI instead of replacing it.
--
-- This is where the fairness invariants are actually enforced, so most of what is
-- below is not "does it behave sensibly" but "can it ever behave unfairly":
--
--   I1/I2  hesitation is never negative. A civilian can be made to act later than
--          vanilla would have, never sooner.
--   I6     compliance is bounded. However defiant, max_shouts_to_comply always works.
--   Lever 4 the evacuation shift is symmetric, so the average civilian's timing is
--          exactly vanilla's.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("core/rng.lua")
mock.load("mind/persona.lua")
mock.load("mind/decide.lua")
local D, P, R = CI.decide, CI.persona, CI.rng

local CFG = {
	report_threshold = 0.62,
	react_delay_max_s = 2.5,
	report_delay_max_s = 4.0,
	evac_delay_spread_s = 4.0,
	compliance_spread = 0.45,
	max_shouts_to_comply = 2,
}

local NEUTRAL = P.neutral()
local function appraisal(c, f) return { confidence = c or 0, fear = f or 0 } end
local function decide(c, f, persona, cfg)
	return D.decide(appraisal(c, f), persona or NEUTRAL, cfg or CFG)
end

--============================================================================
-- the identity -- exactly vanilla
--============================================================================

T.test("the identity intent changes nothing at all", function()
	local i = D.identity(CFG)
	T.eq(i.react_delay_s, 0, "no added reaction delay")
	T.eq(i.report_delay_s, 0, "no added reporting delay")
	T.eq(i.evac_shift_s, 0, "no evacuation shift")
	T.eq(i.compliance_mul, 1, "intimidation works exactly as vanilla")
end)

T.test("an intent always carries every field, so the actuator needs no nil checks", function()
	for _, i in ipairs({ D.identity(CFG), decide(0.5, 0.5) }) do
		for _, key in ipairs({ "react_delay_s", "report_delay_s", "evac_shift_s", "compliance_mul" }) do
			T.eq(type(i[key]), "number", key .. " must always be a number")
		end
	end
end)

--============================================================================
-- I1 / I2 -- hesitation can only ever ADD time
--============================================================================

T.test("no combination of inputs can ever produce a negative delay", function()
	-- The single most important test in the mod. A negative delay would mean a
	-- civilian raising the alarm sooner than vanilla would have -- which is the one
	-- thing the mod promises it can never do.
	R:seed(4242)
	for i = 1, 400 do
		local persona = P.build(R:stream("c" .. i), 1.0)
		for _, c in ipairs({ 0, 0.1, 0.5, 0.62, 0.9, 1 }) do
			for _, f in ipairs({ 0, 0.5, 1 }) do
				local intent = decide(c, f, persona)
				T.gte(intent.react_delay_s, 0, "negative reaction delay")
				T.gte(intent.report_delay_s, 0, "negative reporting delay")
			end
		end
	end
end)

T.test("hesitation never exceeds the configured ceiling", function()
	R:seed(99)
	for i = 1, 400 do
		local persona = P.build(R:stream("c" .. i), 1.0)
		local intent = decide(0, 0, persona)
		T.lte(intent.react_delay_s, CFG.react_delay_max_s, "reaction delay above its cap")
		T.lte(intent.report_delay_s, CFG.report_delay_max_s, "reporting delay above its cap")
	end
end)

T.test("a civilian who is sure acts on vanilla's own schedule", function()
	-- This is what keeps the mod from making stealth easy. Someone who has clearly
	-- seen what is happening does not dither -- the mod adds nothing to their timing.
	local sure = decide(CFG.report_threshold, 0)
	T.eq(sure.react_delay_s, 0, "no hesitation at the threshold")
	T.eq(sure.report_delay_s, 0, "and none in reporting")

	local certain = decide(1.0, 0)
	T.eq(certain.react_delay_s, 0, "and certainly none above it")
	T.eq(certain.report_delay_s, 0, "in either lever")
end)

T.test("an uncertain civilian hesitates most", function()
	local clueless = decide(0, 0)
	T.gt(clueless.react_delay_s, 0, "someone who saw almost nothing pauses")
	T.gt(clueless.report_delay_s, 0, "before doing anything about it")
end)

T.test("hesitation falls monotonically as confidence rises", function()
	local previous_react, previous_report = math.huge, math.huge
	for c = 0, 1, 0.05 do
		local i = decide(c, 0)
		T.lte(i.react_delay_s, previous_react, "reaction delay rose with confidence at " .. c)
		T.lte(i.report_delay_s, previous_report, "reporting delay rose with confidence at " .. c)
		previous_react, previous_report = i.react_delay_s, i.report_delay_s
	end
end)

T.test("a decisive civilian hesitates less, but still never less than none", function()
	local decisive = { nerve = 0, compliance = 0, initiative = 1, sociability = 0, resolve = 0 }
	local ditherer = { nerve = 0, compliance = 0, initiative = -1, sociability = 0, resolve = 0 }
	T.lt(decide(0.2, 0, decisive).report_delay_s, decide(0.2, 0, ditherer).report_delay_s,
		"initiative must shorten the pause")
	T.gte(decide(0.2, 0, decisive).report_delay_s, 0, "but never past zero")
end)

T.test("zeroing the caps reproduces vanilla timing exactly", function()
	local off = {}
	for k, v in pairs(CFG) do off[k] = v end
	off.react_delay_max_s, off.report_delay_max_s = 0, 0
	local i = decide(0, 0, NEUTRAL, off)
	T.eq(i.react_delay_s, 0, "no reaction delay is added")
	T.eq(i.report_delay_s, 0, "and no reporting delay")
end)

--============================================================================
-- I6 -- intimidation stays bounded
--============================================================================

T.test("however defiant, the configured number of shouts always works", function()
	-- compliance_mul scales the submission a shout confers. Vanilla's single shout
	-- maxes the meter, so a multiplier of 1/N means N shouts -- and nothing may ever
	-- push it below that.
	R:seed(7)
	for _, max_shouts in ipairs({ 1, 2, 3, 4 }) do
		local cfg = {}
		for k, v in pairs(CFG) do cfg[k] = v end
		cfg.max_shouts_to_comply = max_shouts
		for i = 1, 300 do
			local persona = P.build(R:stream("c" .. i), 1.0)
			for _, c in ipairs({ 0, 0.5, 1 }) do
				for _, f in ipairs({ 0, 0.5, 1 }) do
					local mul = decide(c, f, persona, cfg).compliance_mul
					T.gte(mul, 1 / max_shouts - 1e-9,
						"a civilian could resist more than " .. max_shouts .. " shouts")
					T.gt(mul, 0, "compliance can never be impossible")
				end
			end
		end
	end
end)

T.test("with no spread every civilian obeys exactly as vanilla does", function()
	local cfg = {}
	for k, v in pairs(CFG) do cfg[k] = v end
	cfg.compliance_spread = 0
	R:seed(11)
	for i = 1, 100 do
		local persona = P.build(R:stream("c" .. i), 1.0)
		T.near(decide(0.5, 0, persona, cfg).compliance_mul, 1, 1e-9,
			"no spread must mean no deviation from vanilla")
	end
end)

T.test("a compliant civilian obeys more readily than a defiant one", function()
	local meek = { nerve = 0, compliance = 1, initiative = 0, sociability = 0, resolve = 0 }
	local defiant = { nerve = 0, compliance = -1, initiative = 0, sociability = 0, resolve = 0 }
	T.gt(decide(0.5, 0, meek).compliance_mul, decide(0.5, 0, defiant).compliance_mul,
		"personality must show in how a shout lands")
end)

T.test("a frightened civilian complies faster than a calm one", function()
	T.gt(decide(0.5, 1).compliance_mul, decide(0.5, 0).compliance_mul,
		"someone already terrified does what they are told")
end)

--============================================================================
-- lever 4 -- the evacuation shift is symmetric
--============================================================================

T.test("the evacuation shift stays inside its configured spread", function()
	R:seed(5150)
	for i = 1, 500 do
		local persona = P.build(R:stream("c" .. i), 1.0)
		local shift = decide(0.5, 0.5, persona).evac_shift_s
		T.between(shift, -CFG.evac_delay_spread_s, CFG.evac_delay_spread_s, "shift out of range")
	end
end)

T.test("the evacuation shift averages to zero across a crowd", function()
	-- Lever 4 widens WHEN civilians leave without changing HOW MANY are still around
	-- on average. An asymmetric shift would be a balance change: fewer hostages
	-- available, or more, depending on which way it leaned.
	R:seed(24680)
	local sum, n = 0, 3000
	for i = 1, n do
		local persona = P.build(R:stream("c" .. i), 1.0)
		sum = sum + decide(0.5, 0.5, persona).evac_shift_s
	end
	T.between(sum / n, -0.15, 0.15, "the average civilian's evacuation timing must be vanilla's")
end)

T.test("a resolute civilian stays longer, a panicky one leaves sooner", function()
	local resolute = { nerve = 0, compliance = 0, initiative = 0, sociability = 0, resolve = 1 }
	local panicky = { nerve = 0, compliance = 0, initiative = 0, sociability = 0, resolve = -1 }
	T.gt(decide(0.5, 0.5, resolute).evac_shift_s, decide(0.5, 0.5, panicky).evac_shift_s,
		"resolve must delay the run for the exit")
end)

T.test("zeroing the spread reproduces vanilla evacuation timing", function()
	local cfg = {}
	for k, v in pairs(CFG) do cfg[k] = v end
	cfg.evac_delay_spread_s = 0
	R:seed(3)
	for i = 1, 100 do
		T.eq(decide(0.5, 0.5, P.build(R:stream("c" .. i), 1.0), cfg).evac_shift_s, 0,
			"no spread must mean no shift")
	end
end)

--============================================================================
-- robustness and determinism
--============================================================================

T.test("the same inputs always give the same intent", function()
	local persona = { nerve = 0.3, compliance = -0.2, initiative = 0.5, sociability = 0, resolve = 0.7 }
	local first = decide(0.3, 0.4, persona)
	for _ = 1, 50 do
		local again = decide(0.3, 0.4, persona)
		for key, v in pairs(first) do
			T.eq(again[key], v, key .. " is not deterministic")
		end
	end
end)

T.test("garbage in never produces an unfair or unusable intent", function()
	local bad_cfgs = {
		{},
		{ report_threshold = 0, react_delay_max_s = 0 / 0, report_delay_max_s = -5,
		  evac_delay_spread_s = math.huge, compliance_spread = "x", max_shouts_to_comply = 0 },
	}
	local bad_appraisals = { {}, { confidence = 0 / 0, fear = math.huge }, nil }

	for _, cfg in ipairs(bad_cfgs) do
		for _, a in ipairs({ bad_appraisals[1], bad_appraisals[2] }) do
			local i = D.decide(a, nil, cfg)
			T.gte(i.react_delay_s, 0, "reaction delay stayed fair")
			T.gte(i.report_delay_s, 0, "reporting delay stayed fair")
			T.gt(i.compliance_mul, 0, "compliance stayed possible")
			T.truthy(i.evac_shift_s == i.evac_shift_s, "the shift is a real number")
		end
	end
	local i = D.decide(nil, nil, nil)
	T.gte(i.react_delay_s, 0, "even with nothing at all")
	T.gt(i.compliance_mul, 0, "in every field")
end)
