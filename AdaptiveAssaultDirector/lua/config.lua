-- Adaptive Assault Director :: every tuning constant, named. The menu and
-- persisted settings write through C.set; everything else reads C.get.

local AAD = _G.AdaptiveAssaultDirector
local C = { _values = {} }
AAD.config = C

C.defaults = {
	enabled = true,

	-- How far from x1.0 the multipliers may travel (0 pins to vanilla).
	strength = 0.7,

	-- Tension dead zone [band_lo, band_hi]; inside it all multipliers are 1.0.
	band_lo = 0.40,
	band_hi = 0.60,
	-- Hysteresis: a zone releases only after re-crossing the edge by this much.
	band_margin = 0.05,

	-- Asymmetric EMA rates (per second). Ease fast when the crew is getting
	-- worse; ramp slowly when they are dominating.
	alpha_ease = 0.30,
	alpha_ramp = 0.06,

	-- Recent-downs signal: exponential decay window and the recent-down count
	-- that saturates the signal at maximum pressure.
	downs_window = 90,
	downs_saturation = 2,

	-- Dominance signal: kills/second that count as full dominance, and the
	-- EMA window smoothing the instantaneous rate.
	kill_rate_saturation = 1.5,
	kill_rate_window = 20,

	-- Pressure component weights (see director/tension.lua).
	w_downs = 0.35,
	w_custody = 0.25,
	w_health = 0.25,
	w_dominance = 0.35,

	-- Multiplier bounds at strength 1.0 (spec section 7).
	bounds = {
		force_lo = 0.7,
		force_hi = 1.3,
		pool_lo = 0.7,
		pool_hi = 1.4,
		sustain_lo = 0.6,
		sustain_hi = 1.5,
		break_lo = 0.6,
		break_hi = 1.6,
	},

	-- Controller tick spacing (seconds of game time) and per-tick CPU budget
	-- (seconds of wall clock).
	tick_interval = 0.5,
	budget_cap = 0.002,

	log_level = "info",
}

function C.get(k)
	local v = C._values[k]

	if v == nil then
		v = C.defaults[k]
	end

	return v
end

function C.set(k, v)
	C._values[k] = v
end

function C.reset()
	C._values = {}
end
