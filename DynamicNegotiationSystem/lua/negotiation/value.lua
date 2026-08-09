-- Dynamic Negotiation System :: negotiation leverage
--
-- One function, and the mod's entire judgement: snapshot -> V in [0,1].
--
--   pool     weighted hostages (weights.lua)
--   capital  pool/(pool+k)          saturating, so a huge pool cannot stall a heist
--   demand   crew in custody        there is something to trade FOR
--   fatigue  assaults + downs       police patience runs out as the heist drags on
--   drama    director state         a running firefight is past talking
--   spent    leverage already used  trading costs capital (see core/session.lua)
--
--   V = clamp( capital x (1 + demand_bonus.demand) x difficulty x drama x (1-fatigue)
--              - spent, 0, 1 )
--
-- Two properties are load-bearing and are pinned by tests:
--   * with no hostages V is EXACTLY 0, so the no-negotiation case is bit-identical
--     to vanilla rather than merely close to it;
--   * V saturates in the pool, so more hostages always helps but never without
--     bound.
--
-- Pure: no engine access, no randomness. Same snapshot in, same number out.

local DNS = _G.DynamicNegotiation
local U = DNS.util
local W = DNS.weights

local V = {}
DNS.value = V

-- The director's drama zone as a multiplier. An unrecognised zone is neutral --
-- a future game build adding a zone name must not silently zero out negotiation.
local function drama_multiplier(zone, cfg)
	if zone == "medium" then return U.num(cfg.drama_medium_mul, 1) end
	if zone == "high" then return U.num(cfg.drama_high_mul, 1) end
	return 1
end

function V.evaluate(snapshot, cfg)
	if type(snapshot) ~= "table" or type(cfg) ~= "table" then return 0 end
	if snapshot.inert then return 0 end

	local pool = W.pool(snapshot.counts, cfg)
	if pool <= 0 then return 0 end

	local capital = U.saturate(pool, U.num(cfg.half_value_pool, 0))
	if capital <= 0 then return 0 end

	local crew = U.num(snapshot.crew_size, 4)
	if crew < 1 then crew = 1 end
	local demand = U.clamp(U.num(snapshot.custody, 0) / crew, 0, 1)

	-- Assaults endured so far. GroupAIStateBesiege increments _assault_number at the
	-- anticipation->build transition (groupaistatebesiege.lua:489), NOT in
	-- _begin_assault_task -- so at the moment the anticipation lever decides, the
	-- counter already holds exactly the number of assaults that came before this one.
	-- Subtracting again would give the first two assaults identical (zero) fatigue.
	local assaults = U.num(snapshot.assault_number, 0)
	if assaults < 0 then assaults = 0 end
	local downs = U.num(snapshot.downs, 0)
	if downs < 0 then downs = 0 end
	local fatigue = U.clamp(
		assaults * U.num(cfg.per_assault_decay, 0) + downs * U.num(cfg.down_decay, 0),
		0, U.clamp(cfg.fatigue_max, 0, 1))

	local difficulty = U.clamp(snapshot.difficulty, 0, 1)
	local difficulty_mul = U.lerp(
		U.num(cfg.difficulty_mul_low, 1),
		U.num(cfg.difficulty_mul_high, 1),
		difficulty)

	local spent = U.num(snapshot.spent, 0)
	if spent < 0 then spent = 0 end

	local v = capital
		* (1 + U.num(cfg.demand_bonus, 0) * demand)
		* difficulty_mul
		* drama_multiplier(snapshot.drama_zone, cfg)
		* (1 - fatigue)
		- spent

	return U.clamp(v, 0, 1)
end
