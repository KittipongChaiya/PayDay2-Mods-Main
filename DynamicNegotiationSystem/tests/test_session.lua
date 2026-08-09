-- Dynamic Negotiation System :: unit tests for core/session.lua
--
-- Session is the only mutable state the mod owns. It exists so leverage can be
-- SPENT: without it, trading a hostage would leave the pool just as persuasive as
-- before and a crew could stall an assault forever. It also carries the per-heist
-- time budget and the "we currently own this override" flags the crash-safe
-- restore path depends on.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")

local DNS = _G.DynamicNegotiation
local S = DNS.session
local cfg = DNS.config.defaults()

T.test("a fresh session is completely neutral", function()
	S.reset()
	T.eq(S.spent(0, cfg), 0)
	T.eq(S.total_extra_s, 0)
	T.eq(S.scale, 1)
	T.falsy(S.is_owned("trade"))
end)

T.test("spending leverage registers immediately", function()
	S.reset()
	S.add_spend(0.25, 100)
	T.near(S.spent(100, cfg), 0.25)
end)

T.test("spending accumulates across trades but is capped at total leverage", function()
	S.reset()
	S.add_spend(0.5, 0)
	S.add_spend(0.5, 0)
	S.add_spend(0.5, 0)
	T.lte(S.spent(0, cfg), 1, "spend must never exceed the leverage that exists")
end)

T.test("spent leverage recovers to nothing over the configured window", function()
	S.reset()
	S.add_spend(0.4, 0)
	T.near(S.spent(0, cfg), 0.4)
	T.lt(S.spent(cfg.spend_recovery_s * 0.5, cfg), 0.4)
	T.eq(S.spent(cfg.spend_recovery_s, cfg), 0)
	T.eq(S.spent(cfg.spend_recovery_s * 10, cfg), 0)
end)

T.test("recovery is monotone -- leverage never comes back faster by waiting less", function()
	S.reset()
	S.add_spend(1, 0)
	local prev = S.spent(0, cfg)
	for t = 1, cfg.spend_recovery_s do
		local now = S.spent(t, cfg)
		T.lte(now, prev, "spend must decay monotonically")
		prev = now
	end
end)

T.test("a second trade during recovery adds to what is still outstanding", function()
	S.reset()
	S.add_spend(0.4, 0)
	local half_way = cfg.spend_recovery_s * 0.5
	local outstanding = S.spent(half_way, cfg)
	S.add_spend(0.4, half_way)
	T.near(S.spent(half_way, cfg), outstanding + 0.4)
end)

T.test("a clock that jumps backwards cannot resurrect spent leverage or produce junk", function()
	S.reset()
	S.add_spend(0.5, 500)
	local v = S.spent(10, cfg)
	T.lte(v, 0.5)
	T.lte(0, v)
	T.truthy(DNS.util.is_finite(v))
end)

T.test("a junk spend amount is ignored rather than poisoning the total", function()
	S.reset()
	S.add_spend(0 / 0, 0)
	S.add_spend(nil, 0)
	S.add_spend(-5, 0)
	T.eq(S.spent(0, cfg), 0)
end)

--============================================================================
-- the per-heist time budget
--============================================================================

T.test("added time accumulates into the per-heist budget", function()
	S.reset()
	S.add_extra(12)
	S.add_extra(8)
	T.eq(S.total_extra_s, 20)
end)

T.test("junk or negative added time is ignored", function()
	S.reset()
	S.add_extra(-10)
	S.add_extra(0 / 0)
	S.add_extra("ages")
	T.eq(S.total_extra_s, 0)
end)

--============================================================================
-- override ownership (the crash-safe restore path)
--============================================================================

T.test("an override can be claimed, read back with its payload, and released", function()
	S.reset()
	local payload = { 30, 30, 30 }
	T.falsy(S.is_owned("hesitation"))

	S.own("hesitation", payload)
	T.truthy(S.is_owned("hesitation"))

	T.eq(S.release("hesitation"), payload, "release hands the payload back for restoration")
	T.falsy(S.is_owned("hesitation"))
end)

T.test("releasing an override twice is a safe no-op -- restore must be idempotent", function()
	S.reset()
	S.own("hesitation", { 1 })
	S.release("hesitation")
	T.eq(S.release("hesitation"), nil)
	T.eq(S.release("never_claimed"), nil)
end)

T.test("claiming an already-owned override keeps the ORIGINAL payload", function()
	S.reset()
	local pristine = { 30, 30, 30 }
	S.own("hesitation", pristine)
	S.own("hesitation", { 99, 99, 99 })
	T.eq(S.release("hesitation"), pristine,
		"a re-entrant claim must not overwrite the pristine values with modified ones")
end)

T.test("reset drops every override, so a new heist never inherits a stale claim", function()
	S.reset()
	S.own("hesitation", { 1 })
	S.own("trade", true)
	S.add_spend(0.5, 0)
	S.add_extra(30)
	S.scale = 0.5

	S.reset()
	T.falsy(S.is_owned("hesitation"))
	T.falsy(S.is_owned("trade"))
	T.eq(S.spent(0, cfg), 0)
	T.eq(S.total_extra_s, 0)
	T.eq(S.scale, 1)
end)

T.test("view() gives policy a plain snapshot it cannot mutate", function()
	S.reset()
	S.add_extra(25)
	S.own("trade", true)
	S.scale = 0.5

	local v = S.view()
	T.eq(v.total_extra_s, 25)
	T.truthy(v.trade_owned)
	T.eq(v.scale, 0.5)

	v.total_extra_s = 999
	T.eq(S.total_extra_s, 25, "the view is a copy, not a live handle")
end)
