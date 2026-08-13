-- Auto Loot Bots :: targeting -- threat scoring and crew focus fire (v5.8)
--
-- The pure half of the Crew Combat Brain's target selection. Everything here is
-- plain values in, plain values out: no engine, no state, so the ordering rules
-- that decide what the whole crew shoots at can be pinned in a headless test.
--
-- WHY FOCUS FIRE. Vanilla team AI picks targets per bot, so four bots spread
-- damage over four cops and every special survives long enough to do its trick.
-- Concentrating the crew on one elected target -- specials first -- is the
-- single highest-value tactical change available without touching how the
-- engine actually shoots.
--
-- The engine-facing half (the attention-selection hook) is installed by
-- TG.install() in a later section of this file -- see Task 4.

local ALB = _G.AutoLootBots

ALB.targeting = ALB.targeting or {}
local TG = ALB.targeting

-- Special-type weights, keyed by the tweak-table ids managers/threat.lua
-- reports. Ordered by how urgently the crew must delete each one: a cloaker or
-- taser removes a player from the fight outright; a medic undoes the crew's
-- work; a sniper and dozer are raw damage; shields are mostly a nuisance the
-- crew shoots around.
TG.SPECIAL_WEIGHT = {
	spooc = 100, taser = 95, tank = 90, medic = 85, sniper = 80,
	phalanx_vip = 70, shield = 60,
}
TG.BASE_WEIGHT = 10

-- Score one enemy row: { type = string|nil, dist = number }.
-- Out of range scores 0 -- an enemy the crew cannot usefully engage is not a
-- candidate, however special it is.
function TG.score(row, opts)
	if type(row) ~= "table" then return 0 end
	opts = opts or {}
	local range = opts.range or 3000
	local dist = tonumber(row.dist) or range
	if dist > range then return 0 end
	local weight = TG.SPECIAL_WEIGHT[row.type] or TG.BASE_WEIGHT
	local proximity = 1 - (dist / range)
	return weight + proximity * (opts.proximity_weight or 20)
end

-- Elect the crew focus target from enemy rows { key, type, dist }.
--
-- HYSTERESIS IS PART OF THE CONTRACT: the incumbent's score is multiplied, so
-- a rival has to beat it by a margin. Without this the focus flips between two
-- comparable enemies every scan and the crew's fire concentrates on nothing.
-- Ties break on the smaller key string so the same rows always elect the same
-- target -- a map that reshuffled would swing every bot's aim for no reason.
function TG.elect(rows, opts)
	if type(rows) ~= "table" then return nil, nil end
	opts = opts or {}
	local hysteresis = opts.hysteresis or 1.3
	local best_key, best_score
	for i = 1, #rows do
		local row = rows[i]
		if type(row) == "table" and row.key ~= nil then
			local s = TG.score(row, opts)
			if row.key == opts.current then s = s * hysteresis end
			if s > 0 then
				if not best_score or s > best_score
					or (s == best_score and tostring(row.key) < tostring(best_key)) then
					best_key, best_score = row.key, s
				end
			end
		end
	end
	return best_key, best_score
end

return TG
