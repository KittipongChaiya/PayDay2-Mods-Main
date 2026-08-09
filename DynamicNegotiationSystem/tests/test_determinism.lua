-- Dynamic Negotiation System :: determinism
--
-- The host drives police behaviour for everyone in the lobby, so the same game
-- state must always produce the same decision. Anything else would make an assault
-- delay depend on when a hook happened to fire.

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
mock.load("negotiation/policy.lua")
mock.load("runtime/snapshot.lua")

local DNS = _G.DynamicNegotiation
local cfg = DNS.config.defaults()

local function snapshot(registry)
	return DNS.snapshot.build {
		state = mock.group_ai_state {
			hostages = 7, police_hostages = 3, assault_number = 2, downs = 1,
			drama_zone = "medium", converted = { a = {}, b = {} },
		},
		trade = mock.trade_manager { queue = { { id = "a" }, { id = "b" } } },
		registry = registry,
		is_host = true,
	}
end

T.test("the same state evaluates to the same leverage every time", function()
	local first = DNS.value.evaluate(snapshot(), cfg)
	for _ = 1, 200 do
		T.eq(DNS.value.evaluate(snapshot(), cfg), first)
	end
end)

T.test("the same leverage produces the same decision every time", function()
	local session = { total_extra_s = 30, trade_owned = false, scale = 1 }
	local first = DNS.policy.decide(0.62, session, cfg)
	for _ = 1, 200 do
		local d = DNS.policy.decide(0.62, session, cfg)
		T.eq(d.anticipation_bonus_s, first.anticipation_bonus_s)
		T.eq(d.control_bonus_s, first.control_bonus_s)
		T.eq(d.force_mul, first.force_mul)
		T.eq(d.trade_engage, first.trade_engage)
	end
end)

T.test("registry iteration order does not change the answer", function()
	-- The registry is keyed by opaque engine keys, so pairs() order is not stable
	-- between runs. Building the same registry from differently-ordered inserts must
	-- still produce an identical snapshot.
	local function build(order)
		local r = {}
		for _, name in ipairs(order) do
			r[name] = { police = true, tweak = name:match("^(%a+)") }
		end
		return r
	end

	local forward = snapshot(build { "tank_1", "taser_2", "swat_3", "shield_4" })
	local reverse = snapshot(build { "shield_4", "swat_3", "taser_2", "tank_1" })

	T.eq(DNS.value.evaluate(forward, cfg), DNS.value.evaluate(reverse, cfg))
	for name, n in pairs(forward.counts.specials or {}) do
		T.eq(reverse.counts.specials[name], n, "special count differs for " .. name)
	end
end)

T.test("an over-full registry is truncated the same way every time", function()
	-- The cap has to drop entries; which ones it drops must not depend on hash order.
	local function build()
		local r = {}
		for i = 1, 12 do
			r["k" .. i] = { police = true, tweak = ({ "tank", "taser", "swat" })[(i % 3) + 1] }
		end
		return r
	end
	local first = snapshot(build())
	for _ = 1, 50 do
		local again = snapshot(build())
		for name, n in pairs(first.counts.specials or {}) do
			T.eq(again.counts.specials[name], n, "truncation differs for " .. name)
		end
	end
end)

T.test("leverage varies smoothly -- a one-hostage change never flips the whole answer", function()
	local previous
	for hostages = 0, 30 do
		local s = DNS.snapshot.build {
			state = mock.group_ai_state { hostages = hostages },
			trade = mock.trade_manager {},
			is_host = true,
		}
		local v = DNS.value.evaluate(s, cfg)
		if previous then
			T.lte(previous, v, "leverage must not decrease as hostages are added")
			T.lte(v - previous, 0.35, "a single hostage must not dominate the value")
		end
		previous = v
	end
end)
