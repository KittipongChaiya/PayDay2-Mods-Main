-- Dynamic Negotiation System :: unit tests for negotiation/policy.lua
--
-- policy turns leverage into the four concrete numbers the levers apply. Every
-- test here is really about one of two guarantees: at V == 0 the mod is a no-op
-- (vanilla identity), and no amount of leverage can exceed a configured cap.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("negotiation/policy.lua")

local DNS = _G.DynamicNegotiation
local P = DNS.policy
local cfg = DNS.config.defaults()

-- Minimal session stand-in: what policy is allowed to read.
local function sess(t)
	t = t or {}
	return {
		total_extra_s = t.total_extra_s or 0,
		trade_owned = t.trade_owned or false,
		scale = t.scale or 1,
	}
end

T.test("zero leverage produces the vanilla identity on every lever", function()
	local d = P.decide(0, sess(), cfg)
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.control_bonus_s, 0)
	T.eq(d.force_mul, 1)
	T.falsy(d.trade_engage)
end)

T.test("full leverage reaches the configured caps and no further", function()
	local d = P.decide(1, sess(), cfg)
	T.near(d.anticipation_bonus_s, cfg.max_extra_anticipation_s)
	T.near(d.control_bonus_s, cfg.max_extra_control_s)
	T.near(d.force_mul, 1 - cfg.max_force_soften)
end)

T.test("leverage above one is clamped rather than extrapolated", function()
	local d = P.decide(12, sess(), cfg)
	T.near(d.anticipation_bonus_s, cfg.max_extra_anticipation_s)
	T.near(d.control_bonus_s, cfg.max_extra_control_s)
	T.lte(1 - cfg.max_force_soften, d.force_mul)
end)

T.test("negative or junk leverage falls back to the vanilla identity", function()
	for _, bad in ipairs({ -1, 0 / 0, math.huge }) do
		local d = P.decide(bad, sess(), cfg)
		T.eq(d.anticipation_bonus_s, 0)
		T.eq(d.control_bonus_s, 0)
		T.eq(d.force_mul, 1)
	end
	local d = P.decide(nil, sess(), cfg)
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.force_mul, 1)
end)

T.test("bonuses scale with leverage between the endpoints", function()
	local half = P.decide(0.5, sess(), cfg)
	T.lt(0, half.anticipation_bonus_s)
	T.lt(half.anticipation_bonus_s, cfg.max_extra_anticipation_s)
	T.lt(half.force_mul, 1)
	T.lt(1 - cfg.max_force_soften, half.force_mul)
end)

T.test("force is never softened past the configured floor", function()
	local hard = DNS.config.defaults()
	hard.max_force_soften = 0.9
	T.lte(1 - hard.max_force_soften, P.decide(1, sess(), hard).force_mul)
	T.lt(0, P.decide(1, sess(), hard).force_mul, "force must never reach zero attackers")
end)

--============================================================================
-- the per-heist budget
--============================================================================

T.test("a spent per-heist budget removes all added time but leaves force softening", function()
	local d = P.decide(1, sess { total_extra_s = cfg.max_total_extra_s }, cfg)
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.control_bonus_s, 0)
	T.lt(d.force_mul, 1, "the time budget must not silently disable the other levers")
end)

T.test("a partly spent budget truncates the bonus to what remains", function()
	local remaining = 10
	local s = sess { total_extra_s = cfg.max_total_extra_s - remaining }
	local d = P.decide(1, s, cfg)
	T.lte(d.anticipation_bonus_s, remaining)
	T.near(d.anticipation_bonus_s, remaining)
end)

T.test("an over-spent budget cannot produce a negative bonus", function()
	local d = P.decide(1, sess { total_extra_s = cfg.max_total_extra_s * 10 }, cfg)
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.control_bonus_s, 0)
end)

T.test("the session scale attenuates every lever, for game modes that need a lighter touch", function()
	local full = P.decide(1, sess { scale = 1 }, cfg)
	local half = P.decide(1, sess { scale = 0.5 }, cfg)
	T.lt(half.anticipation_bonus_s, full.anticipation_bonus_s)
	T.lt(half.control_bonus_s, full.control_bonus_s)
	T.lt(full.force_mul, half.force_mul, "a lighter touch means force closer to vanilla")
end)

T.test("a zero session scale is an exact no-op", function()
	local d = P.decide(1, sess { scale = 0 }, cfg)
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.control_bonus_s, 0)
	T.eq(d.force_mul, 1)
end)

--============================================================================
-- trade-under-fire hysteresis
--============================================================================

T.test("trading under fire engages only above the engage threshold", function()
	T.falsy(P.decide(cfg.trade_engage - 0.01, sess(), cfg).trade_engage)
	T.truthy(P.decide(cfg.trade_engage + 0.01, sess(), cfg).trade_engage)
end)

T.test("once engaged, trading holds down to the lower release threshold", function()
	local between = (cfg.trade_engage + cfg.trade_release) / 2
	T.falsy(P.decide(between, sess { trade_owned = false }, cfg).trade_engage,
		"below engage and not yet owned: must not start")
	T.truthy(P.decide(between, sess { trade_owned = true }, cfg).trade_engage,
		"already owned and above release: must hold")
end)

T.test("trading releases once leverage drops below the release threshold", function()
	T.falsy(P.decide(cfg.trade_release - 0.01, sess { trade_owned = true }, cfg).trade_engage)
end)

T.test("hysteresis does not oscillate across a value walking over the boundary", function()
	local owned = false
	local flips = 0
	for i = 0, 40 do
		local v = cfg.trade_release + (cfg.trade_engage - cfg.trade_release) * (i % 2)
		local nxt = P.decide(v, sess { trade_owned = owned }, cfg).trade_engage and true or false
		if nxt ~= owned then flips = flips + 1 end
		owned = nxt
	end
	T.lte(flips, 1, "a value bouncing inside the band must settle, not toggle every tick")
end)

T.test("trading under fire can be turned off entirely", function()
	local off = DNS.config.defaults()
	off.trade_under_fire = false
	T.falsy(P.decide(1, sess(), off).trade_engage)
	T.falsy(P.decide(1, sess { trade_owned = true }, off).trade_engage)
end)

T.test("policy tolerates a nil session and a nil config", function()
	local d = P.decide(1, nil, cfg)
	T.lte(0, d.anticipation_bonus_s)
	local vanilla = P.decide(1, sess(), nil)
	T.eq(vanilla.anticipation_bonus_s, 0)
	T.eq(vanilla.force_mul, 1)
	T.falsy(vanilla.trade_engage)
end)
