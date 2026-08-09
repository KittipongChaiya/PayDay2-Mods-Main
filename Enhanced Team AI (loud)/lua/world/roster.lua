-- Enhanced Team AI (loud) :: the crew
--
-- Reads managers.groupai:state():all_criminals() once per tick into plain
-- records. Bots and human players are kept apart because they play different
-- roles in the plan: bots take orders, players get protected.
--
-- Sentry guns live in the same table with `ai = false` and `is_deployable`
-- set, so both filters are needed -- a sentry is neither a bot to command nor a
-- teammate to escort.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local Geo = ETAL.geometry

local R = {}

-- GroupAIStateBase writes four different values to record.status, and only two
-- of them mean "down and recoverable":
--
--   "disabled"    on_criminal_disabled   (:1859) -- bleeding out or cuffed
--   "electrified" tased                          -- also recoverable
--   "dead"        unregister_criminal    (:1627), on_criminal_neutralized (:1885)
--   "removed"                            (:2980)
--
-- Treating any truthy status as "downed" makes a corpse a permanent rescue
-- target and hands every enemy standing near it a protection bonus for the rest
-- of the heist. alive() is no defence: a neutralised unit is still alive() for a
-- while after the record is marked dead.
local DOWNED_STATUS = { disabled = true, electrified = true }
local GONE_STATUS = { dead = true, removed = true }

local function read_member(record)
	local unit = record.unit
	if not U.alive_unit(unit) then return nil end
	if record.status and GONE_STATUS[record.status] then return nil end

	local pos, health, downed
	local ok = U.try("roster.read", function()
		pos = Geo.to_point(unit:movement():m_pos())
		local damage = unit:character_damage()
		health = damage and damage:health_ratio() or 1
		downed = (damage and damage.need_revive and damage:need_revive()) or false
		if record.status and DOWNED_STATUS[record.status] then downed = true end
	end)
	if not ok or not pos then return nil end

	return {
		key = unit:key(),
		unit = unit,
		pos = pos,
		health = health or 1,
		downed = downed and true or false,
	}
end

-- Returns { bots = {...}, players = {...}, by_key = { [key] = record } }.
function R.snapshot(t)
	local empty = { bots = {}, players = {}, by_key = {}, t = t }

	local ok, criminals = U.try("roster.all_criminals", function()
		local managers = _G.managers
		local state = managers and managers.groupai and managers.groupai:state()
		return state and state:all_criminals() or nil
	end)
	if not ok or type(criminals) ~= "table" then return empty end

	local bots, players, by_key = {}, {}, {}

	-- Sorted so two ticks over an unchanged crew produce the same order, and so
	-- every downstream tie-break is reproducible.
	for _, u_key in ipairs(U.sorted_keys(criminals)) do
		local record = criminals[u_key]
		if type(record) == "table" and not record.is_deployable then
			local member = read_member(record)
			if member then
				if record.ai then
					bots[#bots + 1] = member
					by_key[member.key] = member
				else
					players[#players + 1] = member
				end
			end
		end
	end

	if L then L:trace(L.SUB.world, "roster: %d bot(s), %d player(s)", #bots, #players) end

	return { bots = bots, players = players, by_key = by_key, t = t }
end

if ETAL then ETAL.roster = R end

return R
