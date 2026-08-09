-- Dynamic Negotiation System :: what a hostage is worth
--
-- Turns "who is being held" into one weighted pool. Three kinds of leverage exist
-- in vanilla and all three are counted here:
--   * civilian hostages  -- the ordinary case;
--   * police hostages    -- a commander is markedly less willing to storm a
--     building holding their own people, so these weigh more;
--   * converted police   -- vanilla already treats a Joker as tradeable
--     (TradeManager:is_trade_allowed accepts converted enemies in place of
--     hostages), so they are leverage too, if less of it.
--
-- Unit types are a DATA table, not code: an unknown type -- a special the base game
-- never allows to be cuffed, or a unit another mod introduced -- resolves to the
-- neutral multiplier instead of being special-cased. There is no heist logic here.
--
-- Pure: no engine access, fully exercised headless.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local W = {}
DNS.weights = W

-- Multiplier applied on top of the police-hostage weight for a named unit type
-- (the unit's tweak-table id). 1 means "counts as an ordinary officer".
W.UNIT_MULTIPLIERS = {
	security = 1,
	cop = 1,
	gangster = 1,
	gensec = 1,
	fbi = 1,
	swat = 1,
	heavy_swat = 1,
	fbi_swat = 1,
	fbi_heavy_swat = 1,
	city_swat = 1,
	sniper = 1.5,
	shield = 1.5,
	medic = 2,
	taser = 2,
	biker_boss = 2,
	phalanx_minion = 2,
	spooc = 2.5,
	phalanx_vip = 3,
	tank = 3,
}

-- The multiplier for a unit type. Config may carry a `unit_multipliers` override
-- table; anything unrecognised -- including a nil or a non-string -- is neutral.
function W.unit_multiplier(name, cfg)
	if type(name) ~= "string" then return 1 end
	local override = type(cfg) == "table" and cfg.unit_multipliers or nil
	if type(override) == "table" and U.is_finite(override[name]) then
		return override[name]
	end
	local m = W.UNIT_MULTIPLIERS[name]
	return U.is_finite(m) and m or 1
end

local function count_of(v)
	local n = U.num(v, 0)
	return n > 0 and n or 0
end

-- The weighted hostage pool.
--
-- `counts` = { civilian, police, converted, specials = { [tweak_id] = n } }.
-- `specials` is a SUBSET of `police`: the engine's police-hostage headcount already
-- includes them, so each declared special is removed from the plain police count
-- before being re-added at its own weight. Counting it twice would let one unusual
-- hostage inflate the pool far past what the commander actually has to lose.
function W.pool(counts, cfg)
	if type(counts) ~= "table" or type(cfg) ~= "table" then return 0 end

	local civilian = count_of(counts.civilian)
	local police = count_of(counts.police)
	local converted = count_of(counts.converted)

	local special_n, special_weighted = 0, 0
	if type(counts.specials) == "table" then
		for name, n in pairs(counts.specials) do
			local c = count_of(n)
			special_n = special_n + c
			special_weighted = special_weighted + c * W.unit_multiplier(name, cfg)
		end
	end

	-- A snapshot claiming more specials than police hostages is inconsistent; take
	-- the specials at their word and floor the remainder rather than going negative.
	local plain_police = police - special_n
	if plain_police < 0 then plain_police = 0 end

	local w_civ = U.num(cfg.w_civilian, 0)
	local w_pol = U.num(cfg.w_police_hostage, 0)
	local w_conv = U.num(cfg.w_converted, 0)

	return w_civ * civilian
		+ w_pol * (plain_police + special_weighted)
		+ w_conv * converted
end
