-- Dynamic Negotiation System :: unit tests for config.lua
--
-- Settings are the only thing the mod persists. The rule under test throughout:
-- a missing, corrupt or hostile settings file must leave the mod fully functional
-- on defaults, and no setting may ever be stored outside its documented range.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")

local DNS = _G.DynamicNegotiation
local C = DNS.config

T.test("defaults() returns a fresh table each call, so callers cannot corrupt them", function()
	local a, b = C.defaults(), C.defaults()
	T.neq(a, b)
	a.w_civilian = 99
	T.neq(C.defaults().w_civilian, 99)
end)

T.test("every setting exposed to the player has a spec with a type and a default", function()
	local n = 0
	for key, spec in pairs(C.SPEC) do
		n = n + 1
		T.truthy(spec.type == "number" or spec.type == "boolean", key .. " has a usable type")
		T.neq(spec.default, nil, key .. " has a default")
		if spec.type == "number" then
			T.truthy(spec.min and spec.max, key .. " has a documented range")
			T.lte(spec.min, spec.default, key .. " default sits inside its range")
			T.lte(spec.default, spec.max, key .. " default sits inside its range")
		end
	end
	T.lt(10, n, "the balance surface should be genuinely configurable")
end)

T.test("defaults() matches the spec exactly", function()
	local d = C.defaults()
	for key, spec in pairs(C.SPEC) do
		T.eq(d[key], spec.default, "default mismatch for " .. key)
	end
end)

T.test("get returns the default until a value is set", function()
	C.reset()
	T.eq(C.get("w_civilian"), C.SPEC.w_civilian.default)
	C.set("w_civilian", 3)
	T.eq(C.get("w_civilian"), 3)
end)

T.test("get on an unknown key returns nil rather than throwing", function()
	T.eq(C.get("no_such_setting"), nil)
	T.eq(C.get(nil), nil)
end)

T.test("set rejects an unknown key", function()
	T.falsy(C.set("no_such_setting", 1))
	T.eq(C.get("no_such_setting"), nil)
end)

T.test("set clamps a number into its documented range instead of rejecting it", function()
	C.reset()
	C.set("max_extra_anticipation_s", 1e9)
	T.eq(C.get("max_extra_anticipation_s"), C.SPEC.max_extra_anticipation_s.max)
	C.set("max_extra_anticipation_s", -50)
	T.eq(C.get("max_extra_anticipation_s"), C.SPEC.max_extra_anticipation_s.min)
end)

T.test("set rejects a value of the wrong type and leaves the old one in place", function()
	C.reset()
	C.set("w_civilian", 2)
	T.falsy(C.set("w_civilian", "heavy"))
	T.eq(C.get("w_civilian"), 2)
	T.falsy(C.set("enabled", 3))
	T.eq(C.get("enabled"), C.SPEC.enabled.default)
end)

T.test("set coerces a boolean setting from the menu's on/off strings", function()
	C.reset()
	T.truthy(C.set("enabled", false))
	T.eq(C.get("enabled"), false)
	T.truthy(C.set("enabled", true))
	T.eq(C.get("enabled"), true)
end)

T.test("NaN and infinity are rejected, never stored", function()
	C.reset()
	T.falsy(C.set("half_value_pool", 0 / 0))
	T.falsy(C.set("half_value_pool", math.huge))
	T.eq(C.get("half_value_pool"), C.SPEC.half_value_pool.default)
end)

T.test("the release threshold is kept strictly below the engage threshold", function()
	C.reset()
	C.set("trade_engage", 0.5)
	C.set("trade_release", 0.9)
	T.lt(C.get("trade_release"), C.get("trade_engage"),
		"an inverted hysteresis band would make the trade lever oscillate every tick")
end)

T.test("the slider the player just moved is not the one that moves back", function()
	-- Both branches of the fix-up used to be byte-identical copy-paste, so setting
	-- trade_release moved trade_release: the value the player had just chosen was
	-- silently discarded, the menu kept displaying it, and save() persisted the one
	-- they never picked.
	C.reset()
	C.set("trade_engage", 0.70)
	C.set("trade_release", 0.68)
	T.eq(C.get("trade_release"), 0.68, "the value just set must survive")
	T.lte(C.MIN_HYSTERESIS_BAND, C.get("trade_engage") - C.get("trade_release"),
		"and the band is restored by moving the OTHER value")
end)

T.test("the hysteresis band survives the bottom of the range", function()
	-- trade_engage = 0 cannot push trade_release to -0.05, so moving one value is not
	-- always enough. A zero band is exactly the flip-flop state -- and the redundant
	-- network broadcast per evaluation -- that the band exists to prevent.
	C.reset()
	C.set("trade_engage", 0)
	T.lte(C.MIN_HYSTERESIS_BAND, C.get("trade_engage") - C.get("trade_release"))

	C.reset()
	C.set("trade_release", 1)
	T.lte(C.MIN_HYSTERESIS_BAND, C.get("trade_engage") - C.get("trade_release"))
end)

T.test("a legitimate hysteresis pair round-trips through the settings file", function()
	-- C.save sorts keys and C.load applies them in file order, so trade_engage is
	-- always read first. Enforcing the band per key made the result depend on that
	-- ordering; it is now settled once, after the whole file has been applied.
	C.reset()
	C.set("trade_engage", 0.70)
	C.set("trade_release", 0.62)
	T.truthy(C.save())

	C.reset()
	T.truthy(C.load())
	T.eq(C.get("trade_engage"), 0.70)
	T.eq(C.get("trade_release"), 0.62, "a valid saved pair must come back unchanged")
end)

T.test("settings survive a save/load round trip", function()
	C.reset()
	C.set("w_civilian", 4.5)
	C.set("enabled", false)
	C.set("log_level", 2)
	T.truthy(C.save())

	C.reset()
	T.eq(C.get("w_civilian"), C.SPEC.w_civilian.default)
	T.truthy(C.load())
	T.eq(C.get("w_civilian"), 4.5)
	T.eq(C.get("enabled"), false)
	T.eq(C.get("log_level"), 2)
end)

T.test("loading a corrupt settings file falls back to defaults without throwing", function()
	C.reset()
	local path = C.save_path()
	local fh = io.open(path, "w")
	fh:write("{ this is not valid \x00 data ][")
	fh:close()

	C.reset()
	T.falsy(C.load(), "a corrupt file must report failure")
	T.eq(C.get("w_civilian"), C.SPEC.w_civilian.default, "and leave defaults intact")
end)

T.test("a settings file carrying unknown or out-of-range keys is sanitised on load", function()
	C.reset()
	local fh = io.open(C.save_path(), "w")
	fh:write('{"w_civilian":1e9,"ghost_setting":7,"enabled":false}')
	fh:close()

	C.reset()
	C.load()
	T.eq(C.get("w_civilian"), C.SPEC.w_civilian.max, "out-of-range values are clamped")
	T.eq(C.get("ghost_setting"), nil, "unknown keys are discarded")
	T.eq(C.get("enabled"), false, "valid keys still apply")
end)

T.test("loading when no settings file exists is a clean no-op on defaults", function()
	C.reset()
	os.remove(C.save_path())
	T.falsy(C.load())
	T.eq(C.get("w_civilian"), C.SPEC.w_civilian.default)
end)

T.test("snapshot() hands the pure layer a plain table of current values", function()
	C.reset()
	C.set("w_civilian", 2.5)
	local s = C.snapshot()
	T.eq(s.w_civilian, 2.5)
	T.eq(s.half_value_pool, C.SPEC.half_value_pool.default)
	s.w_civilian = 99
	T.eq(C.get("w_civilian"), 2.5, "the snapshot is a copy, not a live view")
end)
