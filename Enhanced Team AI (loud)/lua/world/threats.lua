-- Enhanced Team AI (loud) :: the threat picture
--
-- THE central invariant of this mod lives in this file.
--
-- Threats are gathered exclusively from what each bot has already detected
-- through the engine's own perception -- `brain()._logic_data
-- .detected_attention_objects`, the same table vanilla reads when it picks a
-- target. The mod never consults a global enemy list, never raycasts, never asks
-- the group AI who is alive.
--
-- That is the whole difference between a tactics mod and a wallhack. Bots get
-- better at using what they can see; they do not start seeing more. If an enemy
-- has not been perceived, it does not exist here, and no amount of clever
-- scoring downstream can conjure it into a decision.
--
-- The crew's pictures are then merged into one, which is the only "unfair"
-- thing the mod does -- and it is the thing three humans on voice chat do for
-- free.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local Geo = ETAL.geometry

local Th = {}

-- Below this the contact is not something the bot would engage anyway.
local MIN_HOSTILE_REACTION = 7 -- AIAttentionObject.REACT_AIM

local function hostile_enough(attention)
	local floor = (_G.AIAttentionObject and AIAttentionObject.REACT_AIM) or MIN_HOSTILE_REACTION
	return (attention.reaction or 0) >= floor
end

-- Is this a special worth prioritising?
--
-- The obvious-looking field, `attention.is_very_dangerous`, is NOT the answer:
-- coplogicbase.lua:795 sets it for `taser` and `spooc` only, so reading it alone
-- flags Cloakers and Tasers and silently misses every Bulldozer, sniper and
-- medic -- which is most of what a player means by "special".
--
-- The engine's own criterion is `char_tweak.priority_shout`: the field
-- TeamAILogicAssault.find_enemy_to_mark (teamailogicassault.lua:222) uses to
-- decide what is worth shouting about. Verified in charactertweakdata.lua
-- against tank, taser, spooc, sniper, medic, shield, phalanx_minion and the
-- marshal and boss variants.
--
-- Shields are excluded here. They carry a priority_shout because they are worth
-- calling out, but shooting one face-on is wasted ammunition, and they already
-- have their own handling in the scoring layer.
local function is_special(attention)
	if attention.is_shield then return false end
	local char_tweak = attention.char_tweak
	return (char_tweak and char_tweak.priority_shout) and true or false
end

-- Pull one bot's perceived contacts into the shared picture.
local function collect_from_bot(bot, into, order)
	local detected
	local ok = U.try("threats.perception", function()
		local brain = bot.unit:brain()
		local logic_data = brain and brain._logic_data
		detected = logic_data and logic_data.detected_attention_objects or nil
	end)
	if not ok or type(detected) ~= "table" then return end

	for _, u_key in ipairs(U.sorted_keys(detected)) do
		local attention = detected[u_key]
		if type(attention) == "table"
			and attention.identified
			and attention.is_person
			and hostile_enough(attention)
			and U.alive_unit(attention.unit)
		then
			local existing = into[u_key]
			if existing then
				existing.seen_by = existing.seen_by + 1
				existing.seen_by_keys[bot.key] = true
				existing.verified = existing.verified or attention.verified or false
			else
				local pos = Geo.to_point(attention.m_pos) or Geo.to_point(attention.unit:position())
				if pos then
					order[#order + 1] = u_key
					into[u_key] = {
						key = u_key,
						unit = attention.unit,
						pos = pos,
						verified = attention.verified or false,
						reaction = attention.reaction or 0,
						is_special = is_special(attention),
						-- taser and spooc: the two the engine singles out as able
						-- to take a player out of the fight on their own.
						is_very_dangerous = attention.is_very_dangerous and true or false,
						is_shield = attention.is_shield and true or false,
						alert_t = attention.alert_t,
						dmg_t = attention.dmg_t,
						mark_t = attention.mark_t,
						char_tweak = attention.char_tweak,
						seen_by = 1,
						-- Which bots can actually see it. Ordering a bot onto a
						-- contact only its teammate has eyes on is a wasted order.
						seen_by_keys = { [bot.key] = true },
						attention = attention,
						dis = math.huge,
						nearest_bot = nil,
					}
				end
			end
		end
	end
end

-- Distance to the closest bot, which is what "how urgent is this" is measured
-- against -- not distance to whichever bot happened to be read first.
local function measure(threat, bots)
	for _, bot in ipairs(bots) do
		local d = Geo.dist(bot.pos, threat.pos)
		if d < threat.dis then
			threat.dis = d
			threat.nearest_bot = bot.key
		end
	end
end

-- Returns { threats = {...} }, nearest first, bounded.
function Th.snapshot(roster, t)
	local bots = roster and roster.bots or {}
	if #bots == 0 then return { threats = {}, t = t } end

	local config = ETAL.config
	local horizon = config and config:get("threat_horizon") or 2500
	local cap = config and config:get("max_threats") or 24

	local by_key, order = {}, {}
	for _, bot in ipairs(bots) do
		collect_from_bot(bot, by_key, order)
	end

	local in_range = {}
	for _, u_key in ipairs(order) do
		local threat = by_key[u_key]
		measure(threat, bots)
		if threat.dis <= horizon then in_range[#in_range + 1] = threat end
	end

	-- Nearest first. `order` is already deterministic, so equidistant threats
	-- keep a stable relative order rather than shuffling between ticks.
	local rank = {}
	for i, u_key in ipairs(order) do rank[u_key] = i end
	table.sort(in_range, function(a, b)
		if a.dis ~= b.dis then return a.dis < b.dis end
		return rank[a.key] < rank[b.key]
	end)

	-- Budget pressure must never be the reason a Bulldozer goes unnoticed, so
	-- specials are admitted ahead of the cap rather than competing for it.
	local kept, n = {}, 0
	for _, threat in ipairs(in_range) do
		if threat.is_special then
			n = n + 1
			kept[n] = threat
		end
	end
	for _, threat in ipairs(in_range) do
		if not threat.is_special and n < cap then
			n = n + 1
			kept[n] = threat
		end
	end

	if L then L:trace(L.SUB.world, "threats: %d of %d in range", n, #order) end

	return { threats = kept, t = t }
end

if ETAL then ETAL.threats = Th end

return Th
