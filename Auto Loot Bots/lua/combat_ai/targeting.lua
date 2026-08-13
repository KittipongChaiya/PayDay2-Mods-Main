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

--============================================================================
-- the attention hook (engine-facing)
--============================================================================
-- TeamAILogicIdle._get_priority_attention is the one choke point every team-AI
-- logic state consults to choose a target. The wrapper below lets vanilla run
-- its whole selection, then substitutes the crew focus target's attention entry
-- when -- and only when -- the pure decision says that entry is one the bot
-- could genuinely fight right now. Any error inside the override leaves the
-- vanilla answer untouched: a focus-fire bug must degrade to vanilla aim, never
-- to a bot with no target.

-- Should the bot attend the focus instead of vanilla's pick? Pure, so the
-- boundary between "enhancing aim" and "hallucinating a target" is testable:
-- the focus must be identified, VERIFIED (line of sight -- vanilla grants its
-- top priority band only to a visible dangerous special, and the focus claims
-- exactly that band), at combat reaction, and inside range.
function TG.pick(vanilla_key, focus, opts)
	if type(focus) ~= "table" then return "vanilla" end
	if not focus.identified then return "vanilla" end
	if not focus.verified then return "vanilla" end
	local react_combat = (opts and opts.react_combat) or 0
	if not focus.reaction or focus.reaction < react_combat then return "vanilla" end
	if (tonumber(focus.dist) or math.huge) > ((opts and opts.range) or 3000) then
		return "vanilla"
	end
	return "focus"
end

-- The override body, separated from the wrapper so the wrapper's pcall guards
-- all of it. Returns the replacement attention (plus slot and reaction), or nil
-- to keep vanilla's choice.
function TG._override(data, attention_objects, best)
	local CB = ALB.combat_brain
	if not (CB and CB.targeting_active and CB:targeting_active()) then return nil end
	local focus_key = CB:focus_u_key()
	if focus_key == nil then return nil end
	if best and best.u_key == focus_key then return nil end
	local att = attention_objects and attention_objects[focus_key]
	if not att then return nil end
	local dist = 0
	if data and data.m_pos and att.m_pos then
		local okd, d = pcall(function() return mvector3.distance(data.m_pos, att.m_pos) end)
		if okd and type(d) == "number" then dist = d end
	end
	local react_combat = (rawget(_G, "AIAttentionObject")
		and _G.AIAttentionObject.REACT_COMBAT) or 4
	local choice = TG.pick(best and best.u_key, {
		u_key = focus_key,
		identified = att.identified and true or false,
		verified = att.verified and true or false,
		reaction = att.reaction,
		dist = dist,
	}, {
		react_combat = react_combat,
		range = (ALB.settings and ALB.settings.combat_brain_range) or 3000,
	})
	if choice ~= "focus" then return nil end
	-- Slot 1 is the highest-priority band vanilla itself uses for a visible
	-- dangerous special -- the focus target is exactly that claim.
	return att, 1, att.reaction
end

-- Wrap the engine function. Idempotent, and honest about failure: false means
-- "no hook", which the caller logs -- a silently absent hook would present as
-- focus fire that never quite seems to work.
function TG.install()
	if TG._installed then return true end
	local cls = rawget(_G, "TeamAILogicIdle")
	if type(cls) ~= "table" or type(cls._get_priority_attention) ~= "function" then
		return false
	end
	local original = cls._get_priority_attention
	cls._get_priority_attention = function(data, attention_objects, reaction_func, ...)
		local best, slot, reaction = original(data, attention_objects, reaction_func, ...)
		local ok, o_best, o_slot, o_reaction =
			pcall(TG._override, data, attention_objects, best)
		if ok and o_best then return o_best, o_slot, o_reaction end
		return best, slot, reaction
	end
	TG._installed = true
	return true
end

return TG
