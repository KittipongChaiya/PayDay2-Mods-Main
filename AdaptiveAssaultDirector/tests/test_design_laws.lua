-- Adaptive Assault Director :: the design laws.
--
-- Tuning constants are meant to move -- that is the whole point of the tuning
-- pass. These tests are the net under that: they assert the PROPERTIES the
-- director must keep no matter what the numbers become, so a tuning change
-- that breaks the behaviour class fails the build instead of shipping.
--
-- Every law here sweeps the whole input space rather than sampling one case.
-- If you are here because a law failed after a tuning edit: the constant is
-- wrong, not the law. Change a law only with a deliberate design decision.

local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({ "core/util.lua", "config.lua", "director/levers.lua" })
local LV = AAD.levers
local C = AAD.config

-- The sweep: every score at 0.05 spacing, the strength dial's useful range,
-- and all three shipped band presets.
local SCORES = {}

for i = 0, 20 do
	SCORES[#SCORES + 1] = i / 20
end

local STRENGTHS = { 0, 0.25, 0.5, 0.7, 1 }
local BANDS = {
	{ lo = 0.45, hi = 0.55 },
	{ lo = 0.40, hi = 0.60 },
	{ lo = 0.30, hi = 0.70 },
}

local function each_case(fn)
	for _, band in ipairs(BANDS) do
		for _, strength in ipairs(STRENGTHS) do
			for _, score in ipairs(SCORES) do
				C.reset()
				C.set("band_lo", band.lo)
				C.set("band_hi", band.hi)
				C.set("strength", strength)

				for _, zone in ipairs({ "neutral", "high", "low" }) do
					fn(LV.multipliers(score, zone, C), score, zone, strength, band)
				end
			end
		end
	end
end

local function case(score, zone, strength, band)
	return string.format("score=%.2f zone=%s strength=%.2f band=[%.2f,%.2f]",
		score, zone, strength, band.lo, band.hi)
end

-- LAW 1 -----------------------------------------------------------------
-- Strength 0 means vanilla. Not "close to vanilla" -- the hooks compare
-- against 1 exactly to decide whether to write at all (hooks.lua:89, :109,
-- :133), so a multiplier of 0.9999 would start writing values vanilla never
-- asked for. Exact equality is the contract.
T.test("law: at strength 0 every multiplier is exactly 1", function()
	each_case(function(m, score, zone, strength, band)
		if strength == 0 then
			local c = case(score, zone, strength, band)
			T.eq(m.force, 1, "force not exactly 1: " .. c)
			T.eq(m.force_pool, 1, "force_pool not exactly 1: " .. c)
			T.eq(m.sustain, 1, "sustain not exactly 1: " .. c)
			T.eq(m.break_len, 1, "break_len not exactly 1: " .. c)
		end
	end)
end)

-- LAW 2 -----------------------------------------------------------------
-- The direction never inverts. This is the mod's entire premise: a crew that
-- is drowning must never be handed a HARDER assault. Nothing about tuning may
-- flip these inequalities.
T.test("law: a struggling crew is never handed a harder assault", function()
	each_case(function(m, score, zone, strength, band)
		if zone == "high" then
			local c = case(score, zone, strength, band)
			T.lte(m.force, 1, "force rose while the crew was struggling: " .. c)
			T.lte(m.force_pool, 1, "pool rose while the crew was struggling: " .. c)
			T.lte(m.sustain, 1, "sustain rose while the crew was struggling: " .. c)
			T.lte(1, m.break_len, "break shortened while the crew was struggling: " .. c)
		end
	end)
end)

T.test("law: a dominant crew is never handed an easier assault", function()
	each_case(function(m, score, zone, strength, band)
		if zone == "low" then
			local c = case(score, zone, strength, band)
			T.lte(1, m.force, "force fell while the crew was dominant: " .. c)
			T.lte(1, m.force_pool, "pool fell while the crew was dominant: " .. c)
			T.lte(1, m.sustain, "sustain fell while the crew was dominant: " .. c)
			T.lte(m.break_len, 1, "break lengthened while the crew was dominant: " .. c)
		end
	end)
end)

T.test("law: the neutral zone is always exactly vanilla", function()
	each_case(function(m, score, zone, strength, band)
		if zone == "neutral" then
			local c = case(score, zone, strength, band)
			T.eq(m.force, 1, "force left vanilla inside the band: " .. c)
			T.eq(m.force_pool, 1, "pool left vanilla inside the band: " .. c)
			T.eq(m.sustain, 1, "sustain left vanilla inside the band: " .. c)
			T.eq(m.break_len, 1, "break left vanilla inside the band: " .. c)
		end
	end)
end)

-- LAW 3 -----------------------------------------------------------------
-- Deeper into a zone is never a gentler response. A non-monotone lever would
-- mean the director backs off precisely when the crew needs it most, and the
-- direction law above would not catch it.
T.test("law: response strength is monotone in how deep the score sits", function()
	for _, band in ipairs(BANDS) do
		C.reset()
		C.set("band_lo", band.lo)
		C.set("band_hi", band.hi)
		C.set("strength", 1)

		local prev

		-- Rising score in the high zone: easing must only ever deepen.
		for _, score in ipairs(SCORES) do
			local m = LV.multipliers(score, "high", C)

			if prev then
				T.lte(m.force, prev.force + 1e-12, "force eased then un-eased at " .. score)
				T.lte(m.sustain, prev.sustain + 1e-12, "sustain eased then un-eased at " .. score)
				T.lte(prev.break_len - 1e-12, m.break_len, "break grew then shrank at " .. score)
			end

			prev = m
		end

		prev = nil

		-- Falling score in the low zone: ramping must only ever deepen.
		for i = #SCORES, 1, -1 do
			local m = LV.multipliers(SCORES[i], "low", C)

			if prev then
				T.lte(prev.force - 1e-12, m.force, "force ramped then un-ramped at " .. SCORES[i])
				T.lte(prev.sustain - 1e-12, m.sustain, "sustain ramped then un-ramped at " .. SCORES[i])
				T.lte(m.break_len, prev.break_len + 1e-12, "break shrank then grew at " .. SCORES[i])
			end

			prev = m
		end
	end
end)

-- LAW 4 -----------------------------------------------------------------
-- The configured bounds are absolute. They are what the README promises the
-- player (README.md:27-29) and what makes the mod safe to leave installed.
T.test("law: no multiplier ever escapes its configured bounds", function()
	each_case(function(m, score, zone, strength, band)
		local b = C.get("bounds")
		local c = case(score, zone, strength, band)

		T.lte(b.force_lo - 1e-12, m.force, "force under bound: " .. c)
		T.lte(m.force, b.force_hi + 1e-12, "force over bound: " .. c)
		T.lte(b.pool_lo - 1e-12, m.force_pool, "pool under bound: " .. c)
		T.lte(m.force_pool, b.pool_hi + 1e-12, "pool over bound: " .. c)
		T.lte(b.sustain_lo - 1e-12, m.sustain, "sustain under bound: " .. c)
		T.lte(m.sustain, b.sustain_hi + 1e-12, "sustain over bound: " .. c)
		T.lte(b.break_lo - 1e-12, m.break_len, "break under bound: " .. c)
		T.lte(m.break_len, b.break_hi + 1e-12, "break over bound: " .. c)
	end)
end)

-- LAW 5 -----------------------------------------------------------------
-- The lever table is pure and the shared NEUTRAL constant is never written
-- through. levers.lua:12-15 documents NEUTRAL as read-only mod-wide; a single
-- write through it would silently corrupt every inactive path at once.
T.test("law: multipliers() is pure -- same inputs, same outputs, no state", function()
	C.reset()
	C.set("strength", 1)

	for _, score in ipairs(SCORES) do
		local a = LV.multipliers(score, "high", C)
		local b = LV.multipliers(score, "high", C)

		T.eq(a.force, b.force, "force differed between identical calls")
		T.eq(a.force_pool, b.force_pool, "pool differed between identical calls")
		T.eq(a.sustain, b.sustain, "sustain differed between identical calls")
		T.eq(a.break_len, b.break_len, "break differed between identical calls")
		T.neq(a, b, "multipliers() must return a fresh table, not a shared one")
	end
end)

T.test("law: the shared NEUTRAL constant is never mutated", function()
	each_case(function(m)
		m.force = 99
		m.force_pool = 99
		m.sustain = 99
		m.break_len = 99
	end)

	T.eq(LV.NEUTRAL.force, 1, "NEUTRAL.force was written through")
	T.eq(LV.NEUTRAL.force_pool, 1, "NEUTRAL.force_pool was written through")
	T.eq(LV.NEUTRAL.sustain, 1, "NEUTRAL.sustain was written through")
	T.eq(LV.NEUTRAL.break_len, 1, "NEUTRAL.break_len was written through")
end)
