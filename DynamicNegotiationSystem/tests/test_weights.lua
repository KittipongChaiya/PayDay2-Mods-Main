-- Dynamic Negotiation System :: unit tests for negotiation/weights.lua
--
-- weights turns "who is being held" into one number. The properties that matter:
-- a police hostage is worth more leverage than a civilian, a special unit is worth
-- more than an ordinary cop, and a special is never counted twice (it is already
-- inside the police-hostage headcount the engine reports).

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("negotiation/weights.lua")

local DNS = _G.DynamicNegotiation
local W = DNS.weights
local cfg = DNS.config.defaults()

local function counts(t)
	t = t or {}
	return {
		civilian = t.civilian or 0,
		police = t.police or 0,
		converted = t.converted or 0,
		specials = t.specials or nil,
	}
end

T.test("an empty pool is worth exactly zero", function()
	T.eq(W.pool(counts(), cfg), 0)
end)

T.test("a civilian hostage is worth the civilian weight", function()
	T.near(W.pool(counts { civilian = 1 }, cfg), cfg.w_civilian)
end)

T.test("a police hostage outweighs a civilian hostage", function()
	T.lt(W.pool(counts { civilian = 1 }, cfg), W.pool(counts { police = 1 }, cfg))
end)

T.test("a converted cop is worth leverage, between a civilian and a police hostage", function()
	local civ = W.pool(counts { civilian = 1 }, cfg)
	local conv = W.pool(counts { converted = 1 }, cfg)
	local pol = W.pool(counts { police = 1 }, cfg)
	T.lt(civ, conv)
	T.lt(conv, pol)
end)

T.test("the pool is monotone in every count", function()
	local base = W.pool(counts { civilian = 2, police = 1, converted = 1 }, cfg)
	T.lt(base, W.pool(counts { civilian = 3, police = 1, converted = 1 }, cfg))
	T.lt(base, W.pool(counts { civilian = 2, police = 2, converted = 1 }, cfg))
	T.lt(base, W.pool(counts { civilian = 2, police = 1, converted = 2 }, cfg))
end)

T.test("the pool is linear in count -- saturation happens later, not here", function()
	T.near(W.pool(counts { civilian = 4 }, cfg), 4 * W.pool(counts { civilian = 1 }, cfg))
end)

T.test("an unknown unit type resolves to the neutral multiplier", function()
	T.eq(W.unit_multiplier("some_mod_added_unit", cfg), 1)
	T.eq(W.unit_multiplier(nil, cfg), 1)
	T.eq(W.unit_multiplier(42, cfg), 1)
end)

T.test("a special unit type carries a multiplier above one", function()
	T.lt(1, W.unit_multiplier("tank", cfg))
	T.lt(1, W.unit_multiplier("taser", cfg))
end)

T.test("a special hostage is reweighted, not double counted", function()
	-- The engine's police headcount already includes the special. Declaring it as a
	-- special must REPLACE its ordinary police weight, never add a second one.
	local plain = W.pool(counts { police = 2 }, cfg)
	local with_special = W.pool(counts { police = 2, specials = { tank = 1 } }, cfg)
	local expected = cfg.w_police_hostage * (1 + W.unit_multiplier("tank", cfg))
	T.near(with_special, expected, 1e-9)
	T.lt(plain, with_special)
end)

T.test("more specials than the reported police headcount cannot go negative", function()
	local v = W.pool(counts { police = 1, specials = { tank = 5 } }, cfg)
	T.lte(0, v, "an inconsistent snapshot must never produce a negative pool")
end)

T.test("negative or junk counts are treated as zero rather than subtracting leverage", function()
	T.eq(W.pool(counts { civilian = -5 }, cfg), 0)
	T.eq(W.pool(counts { civilian = 0 / 0 }, cfg), 0)
	T.eq(W.pool({ civilian = "lots" }, cfg), 0)
end)

T.test("a nil or malformed counts table yields zero instead of throwing", function()
	T.eq(W.pool(nil, cfg), 0)
	T.eq(W.pool("not a table", cfg), 0)
	T.eq(W.pool(counts { civilian = 3 }, nil), 0, "no config means no leverage, not a crash")
end)

T.test("weights come from config, so retuning changes the pool", function()
	local tuned = DNS.config.defaults()
	tuned.w_civilian = 10
	T.near(W.pool(counts { civilian = 1 }, tuned), 10)
end)
