-- Adaptive Assault Director :: tension -> pacing multipliers. Pure.
--
-- Depth is how far the score sits beyond its band edge, normalised to the
-- room it has left, then scaled by the strength dial. Depth 0 is the band
-- edge (all x1.0), depth 1 is the score pinned at 0 or 1 (full bounds).

local AAD = _G.AdaptiveAssaultDirector
local U = AAD.util
local LV = {}
AAD.levers = LV

-- Shared frozen constant: aliased by the controller's inactive paths and
-- returned to hooks. Every consumer must treat it as READ-ONLY -- a single
-- write through it would corrupt neutral behavior mod-wide.
LV.NEUTRAL = { force = 1, force_pool = 1, sustain = 1, break_len = 1 }

function LV.multipliers(score, zone, config)
	local strength = U.clamp(config.get("strength"), 0, 1)

	if zone == "neutral" or strength == 0 then
		return { force = 1, force_pool = 1, sustain = 1, break_len = 1 }
	end

	local b = config.get("bounds")

	if zone == "high" then
		-- Crew struggling: ease off.
		local hi = config.get("band_hi")
		local d = U.clamp((score - hi) / (1 - hi), 0, 1) * strength

		return {
			force = U.lerp(1, b.force_lo, d),
			force_pool = U.lerp(1, b.pool_lo, d),
			sustain = U.lerp(1, b.sustain_lo, d),
			break_len = U.lerp(1, b.break_hi, d),
		}
	end

	-- Crew dominant: ramp up.
	local lo = config.get("band_lo")
	local d = U.clamp((lo - score) / lo, 0, 1) * strength

	return {
		force = U.lerp(1, b.force_hi, d),
		force_pool = U.lerp(1, b.pool_hi, d),
		sustain = U.lerp(1, b.sustain_hi, d),
		break_len = U.lerp(1, b.break_lo, d),
	}
end
