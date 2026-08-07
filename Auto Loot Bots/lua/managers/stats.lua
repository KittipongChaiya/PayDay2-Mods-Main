-- Auto Loot Bots :: statistics manager (v3)
--
-- Accumulates session logistics stats from events for the options "Log
-- Statistics" action and the debug overlay. Purely observational: it never
-- influences behaviour, and every counter is event-driven (no polling).
--
-- Sources:
--   bag_secured   -> bags secured by anyone (game-wide)
--   alb_delivered -> a bag OUR bot delivered (with value and bot key)
--   alb_staged    -> a staging hop performed
--   alb_relay     -> a bot-to-bot relay handoff
--   navigation manager -> stuck recoveries (pulled at report time)

local ALB = _G.AutoLootBots

ALB.stats = ALB.stats or ALB.Manager.new("stats")
local ST = ALB.stats

local function blank()
	return { secured = 0, delivered = 0, value = 0, staged = 0, relays = 0,
		tasks_done = 0, by_task = {}, by_bot = {}, start_t = 0 }
end

ST._d = ST._d or blank()

function ST:reset(now)
	self._d = blank()
	self._d.start_t = now or 0
end

function ST:on_start()
	self:reset(TimerManager and TimerManager:game():time() or 0)
	local E = ALB.events
	if not E then return end
	E:subscribe("bag_secured", "stats", function() ST._d.secured = ST._d.secured + 1 end)
	E:subscribe("alb_delivered", "stats", function(d)
		ST._d.delivered = ST._d.delivered + 1
		ST._d.value = ST._d.value + ((d and d.value) or 0)
		if d and d.bot_key then ST._d.by_bot[d.bot_key] = (ST._d.by_bot[d.bot_key] or 0) + 1 end
	end)
	E:subscribe("alb_staged", "stats", function() ST._d.staged = ST._d.staged + 1 end)
	E:subscribe("alb_relay", "stats", function() ST._d.relays = ST._d.relays + 1 end)
	-- v4: a coordinator task instance that completed successfully (drill fixed, ECM
	-- placed, ...). Only "done" is a completion; timeouts/invalidations don't count.
	E:subscribe("alb_task_done", "stats", function(d)
		if d and d.reason == "done" then
			ST._d.tasks_done = ST._d.tasks_done + 1
			if d.type then ST._d.by_task[d.type] = (ST._d.by_task[d.type] or 0) + 1 end
		end
	end)
end

function ST:on_stop()
	local E = ALB.events
	if not E then return end
	for _, ev in ipairs({ "bag_secured", "alb_delivered", "alb_staged", "alb_relay", "alb_task_done" }) do
		E:unsubscribe(ev, "stats")
	end
end

function ST:snapshot()
	local recoveries = (ALB.navigation and ALB.navigation.stuck_recoveries and ALB.navigation:stuck_recoveries()) or 0
	local bots = 0
	for _ in pairs(self._d.by_bot) do bots = bots + 1 end
	local by_task = {}
	for k, v in pairs(self._d.by_task) do by_task[k] = v end
	return {
		secured = self._d.secured,
		delivered = self._d.delivered,
		value = self._d.value,
		staged = self._d.staged,
		relays = self._d.relays,
		recoveries = recoveries,
		contributing_bots = bots,
		tasks_done = self._d.tasks_done,
		by_task = by_task,
	}
end

function ST:report()
	local s = self:snapshot()
	local line = string.format(
		"stats | delivered=%d value=%d secured=%d staged=%d relays=%d recoveries=%d bots=%d tasks=%d",
		s.delivered, s.value, s.secured, s.staged, s.relays, s.recoveries, s.contributing_bots, s.tasks_done)
	-- Append the per-task-type breakdown when any coordinator task has completed.
	local parts = {}
	for k, v in pairs(s.by_task) do parts[#parts + 1] = k .. "=" .. v end
	if #parts > 0 then
		table.sort(parts)
		line = line .. " [" .. table.concat(parts, " ") .. "]"
	end
	return line
end

if ALB.registry then ALB.registry:register(ST) end
