-- Auto Loot Bots :: priority manager (suspend / resume)
--
-- Higher-priority duties always come before looting. Two layers:
--   * Automatic (no code needed here): surviving combat, vanilla revives, player
--     orders, hostage handling -- all block loot assignment through the vanilla
--     is_available_for_assignment gate and the objectives' interrupt settings.
--   * Explicit: an empty-handed looter near a downed ally is released so vanilla
--     logic reclaims it for the revive; a bot already carrying a bag finishes its
--     delivery first (it can't revive with its hands full anyway).
--
-- Loot jobs are only ever SUSPENDED (state kept / bag stays linked), so once the
-- higher-priority duty ends the delivery resumes seamlessly via the controller.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger
local util = ALB.util
local bots = ALB.bots

ALB.priorities = ALB.priorities or {}
local P = ALB.priorities

-- Downed allies (players or bots) that currently need reviving.
function P:downed_allies()
	local out = {}
	local gstate = managers.groupai and managers.groupai:state()
	if not gstate or not gstate.all_char_criminals then return out end
	for _, entry in pairs(gstate:all_char_criminals()) do
		local unit = entry and entry.unit
		if util.is_alive(unit) then
			local dmg = unit.character_damage and unit:character_damage()
			local mov = unit.movement and unit:movement()
			local needs = (dmg and dmg.need_revive and dmg:need_revive())
				or (mov and mov.downed and mov:downed())
			if needs then out[#out + 1] = unit end
		end
	end
	return out
end

function P:should_yield_for_revive(bot, downed_list)
	if not ALB.settings.revive_priority then return false end
	if not downed_list or #downed_list == 0 then return false end
	if bots.is_carrying(bot) then return false end       -- hands full: finish delivery
	local range = ALB.settings.revive_range or 2500
	local bpos = bot:position()
	for _, downed in ipairs(downed_list) do
		if util.is_alive(downed) and downed ~= bot then
			if util.dis(bpos, downed:position()) <= range then
				return true
			end
		end
	end
	return false
end

-- Remove bots that should be doing something higher-priority than looting
-- (reviving a nearby ally, or reserved as a relay receiver).
function P:filter_loot_candidates(free)
	local downed = self:downed_allies()
	local out = {}
	for _, bot in ipairs(free) do
		local reserved_receiver = ALB.relay and ALB.relay.is_receiver and ALB.relay:is_receiver(bot:key())
		if not reserved_receiver and not self:should_yield_for_revive(bot, downed) then
			out[#out + 1] = bot
		end
	end
	return out
end

-- Suspend in-progress (empty-handed) loot jobs whose bot should be reviving, so
-- vanilla logic takes over the revive. Carrying bots are left to finish.
function P:apply()
	if not ALB.settings.revive_priority then return end
	local downed = self:downed_allies()
	if #downed == 0 then return end
	for _, job in pairs(ALB.jobs.by_bot) do
		if job.phase == "pickup" then
			local bot = job.bot_unit
			if util.is_alive(bot) and self:should_yield_for_revive(bot, downed) then
				L:info(L.SUB.priorities, { bot = job.bot_key, task = job.id, bag = job.bag_key },
					"suspending loot job to revive an ally")
				util.try(function() bot:brain():set_objective(nil) end, "yield objective")
				ALB.jobs:_finish(job)
			end
		end
	end
end
