-- Dynamic Negotiation System :: leverage -> lever settings
--
-- The one place that decides how much relief a given amount of leverage buys. It
-- returns four numbers and nothing else; the levers apply them without judgement.
--
--   anticipation_bonus_s  seconds added to the pre-assault stand-off
--   control_bonus_s       seconds added to the control phase between assaults
--   force_mul             multiplier on the assault's committed force
--   trade_engage          whether trading should continue during an active assault
--
-- Every output is bounded by a configured cap, and the two time bonuses also draw
-- from one shared per-heist budget -- so however the weights are tuned, the total
-- delay a single heist can accumulate has a hard ceiling.
--
-- Pure: no engine access, no randomness, no state of its own.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local P = {}
DNS.policy = P

-- An absolute floor on the force multiplier, independent of configuration. Even a
-- hostile config must not be able to reduce an assault to a token gesture.
P.MIN_FORCE_MUL = 0.5

-- What the mod looks like when it is doing nothing at all. Returned whenever
-- leverage is absent or the inputs cannot be trusted, and used by the fallback
-- tests as the definition of "vanilla".
function P.identity()
	return {
		anticipation_bonus_s = 0,
		control_bonus_s = 0,
		force_mul = 1,
		trade_engage = false,
	}
end

function P.decide(leverage, session, cfg)
	if type(cfg) ~= "table" then return P.identity() end

	local v = U.clamp(leverage, 0, 1)

	-- The session scale attenuates every lever at once: it is how a game mode that
	-- wants a lighter touch (Crime Spree) is expressed without a second code path.
	local scale = 1
	local budget_spent = 0
	local trade_owned = false
	if type(session) == "table" then
		scale = U.clamp(session.scale, 0, 1)
		budget_spent = U.num(session.total_extra_s, 0)
		if budget_spent < 0 then budget_spent = 0 end
		trade_owned = session.trade_owned and true or false
	end

	if scale <= 0 or v <= 0 then return P.identity() end

	local effect = v * scale

	-- Both time levers draw from one per-heist budget, so they cannot conspire to
	-- exceed the ceiling by being individually within their own caps.
	local remaining = U.num(cfg.max_total_extra_s, 0) - budget_spent
	if remaining < 0 then remaining = 0 end

	local anticipation = U.num(cfg.max_extra_anticipation_s, 0) * effect
	if anticipation > remaining then anticipation = remaining end

	local control = U.num(cfg.max_extra_control_s, 0) * effect
	if control > remaining then control = remaining end

	local force_mul = 1 - U.clamp(cfg.max_force_soften, 0, 1) * effect
	if force_mul < P.MIN_FORCE_MUL then force_mul = P.MIN_FORCE_MUL end

	-- Hysteresis: engaging takes more leverage than holding. Without the band, a
	-- value hovering at the threshold would flip the trade countdown -- and its
	-- network broadcast -- on every evaluation.
	local trade_engage = false
	if cfg.trade_under_fire then
		local threshold = trade_owned
			and U.clamp(cfg.trade_release, 0, 1)
			or U.clamp(cfg.trade_engage, 0, 1)
		trade_engage = v >= threshold
	end

	return {
		anticipation_bonus_s = anticipation,
		control_bonus_s = control,
		force_mul = force_mul,
		trade_engage = trade_engage,
	}
end
