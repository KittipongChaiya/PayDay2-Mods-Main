local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load("config.lua")
local C = AAD.config

T.test("config: get returns defaults when nothing is set", function()
	T.eq(C.get("enabled"), true)
	T.near(C.get("strength"), 0.7)
	T.near(C.get("band_lo"), 0.40)
	T.near(C.get("band_hi"), 0.60)
end)

T.test("config: set overrides, reset restores", function()
	C.set("strength", 0.2)
	T.near(C.get("strength"), 0.2)
	C.reset()
	T.near(C.get("strength"), 0.7)
end)

T.test("config: unknown keys are nil, not errors", function()
	T.eq(C.get("no_such_key"), nil)
end)

T.test("config: every constant the model needs exists with a sane value", function()
	local required = {
		"band_margin", "alpha_ease", "alpha_ramp",
		"downs_window", "downs_saturation",
		"kill_rate_saturation", "kill_rate_window",
		"w_downs", "w_custody", "w_health", "w_dominance",
		"tick_interval", "budget_cap",
	}
	for _, k in ipairs(required) do
		T.truthy(type(C.get(k)) == "number", "missing numeric default: " .. k)
	end
	local b = C.get("bounds")
	T.truthy(type(b) == "table", "bounds table")
	for _, k in ipairs({ "force_lo", "force_hi", "pool_lo", "pool_hi",
		"sustain_lo", "sustain_hi", "break_lo", "break_hi" }) do
		T.truthy(type(b[k]) == "number", "missing bound: " .. k)
	end
	T.lt(b.force_lo, 1)
	T.lt(1, b.force_hi)
end)

T.test("config: asymmetric response -- easing is faster than ramping", function()
	T.lt(C.get("alpha_ramp"), C.get("alpha_ease"))
end)
