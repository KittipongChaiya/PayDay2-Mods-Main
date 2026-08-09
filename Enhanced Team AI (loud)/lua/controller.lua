-- Enhanced Team AI (loud) :: the controller
--
-- The single tick. Called from a post-hook on GameSetup:update, which the engine
-- runs every frame during a heist and nowhere else.
--
-- On a frame where nothing is due -- which is most frames -- this costs one
-- number comparison. On a frame where the gate is shut it costs two. That is
-- deliberate: the mod is installed on machines that also run the game.
--
-- The order of a tick is fixed and one-directional:
--
--   gate -> roster -> threats -> plan -> blackboard -> rescue -> prune
--
-- Nothing reads back up the chain, so the whole thing is a pipeline whose stages
-- can be dropped from the bottom when the budget says so.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local E = ETAL.events

local Ctl = {
	_next_tick_t = 0,
	_last_threats = nil,
	_ticks = 0,
	_last_plan = nil,
	_last_report = { bots = 0, threats = 0 },
	_cleared = true,
}

-- Advice must outlive the gap to the next tick, or a wrapper firing between
-- ticks reads nothing and the bot falls back to vanilla mid-fight. One and a
-- half intervals gives margin without letting a stale plan linger.
Ctl.TTL_MULTIPLE = 1.5

function Ctl:ticks() return self._ticks end

function Ctl:reset()
	self._next_tick_t = 0
	self._ticks = 0
	self._last_plan = nil
	self._last_report = { bots = 0, threats = 0 }
	self._cleared = true
	self._last_threats = nil
	ETAL.blackboard:clear()
	ETAL.budget:reset()
	ETAL.gate:reset()
	ETAL.cadence.prune({})
	if ETAL.interop then ETAL.interop.reset() end
	ETAL.util.reset_errors()

	-- Put the engine back as we found it. Without this the wrappers stay
	-- installed through the main menu and the whole of the next heist's stealth
	-- phase -- the "nothing is installed before the alarm" guarantee would hold
	-- only for the first heist of a session. restore() declines to unhook any
	-- seam another mod has layered on top of since, so this is safe to call.
	ETAL.patch:restore()
end

-- Subscribe the parts of the mod that react to the alarm rather than to a tick.
function Ctl:attach()
	ETAL.patch:listen()
	ETAL.gate:register_listener()
	return true
end

function Ctl:update(t, dt)
	if t < self._next_tick_t then return end

	local config = ETAL.config
	self._next_tick_t = t + (config and config:get("tick_interval") or 0.25)

	-- The alarm listener can only be registered once there is a group AI state to
	-- register it on, which is not true in the main menu. Retry here rather than
	-- leaving it to the one attempt at heist setup: without the listener the mod
	-- still works -- the per-tick re-read below is the authority -- but the gate
	-- would open up to a tick late.
	if not ETAL.gate:listening() then ETAL.gate:register_listener() end

	-- The gate re-read is cheap and covers the cases the alarm listener cannot:
	-- the mod being switched off, the budget detaching, a heist ending.
	ETAL.gate:evaluate(t)

	if not ETAL.gate:is_open() then
		if not self._cleared then
			ETAL.blackboard:clear()
			self._cleared = true
			self._last_plan = nil
		end
		return
	end

	self._cleared = false
	self._ticks = self._ticks + 1

	local budget = ETAL.budget
	budget:begin_tick()

	-- Everything inside is contained: an exception here would surface inside
	-- GameSetup:update and take the heist down.
	U.try("controller.tick", function() self:_tick(t) end)

	budget:end_tick()
end

function Ctl:_tick(t)
	local config = ETAL.config
	local budget = ETAL.budget

	local roster = ETAL.roster.snapshot(t)

	local live = {}
	for _, bot in ipairs(roster.bots) do live[bot.key] = true end
	ETAL.blackboard:prune(live)
	ETAL.cadence.prune(live)

	if #roster.bots == 0 then
		self._last_report = { bots = 0, threats = 0 }
		return
	end

	-- Perception is the expensive half of the tick: it walks every bot's
	-- attention table. Reusing the previous picture is the first thing given up.
	local threats
	if budget:should_run("threats") or not self._last_threats then
		threats = ETAL.threats.snapshot(roster, t)
		self._last_threats = threats
	else
		threats = self._last_threats
	end

	local plan
	if budget:should_run("command") then
		plan = ETAL.commander.plan(
			{ roster = roster, threats = threats, t = t },
			{
				concentration = config:get("focus_fire") and config:get("focus_concentration") or 0,
				cooldown = config:get("focus_switch_cooldown"),
				protect_radius = config:get("player_protection") and config:get("protect_radius") or 0,
				allow_flanking = config:get("flanking"),
				special_priority = config:get("special_priority"),
				suppression_awareness = config:get("suppression_awareness"),
				survival = config:get("retreat"),
				previous = self._last_plan and self._last_plan.focus or nil,
				ttl = config:get("tick_interval") * Ctl.TTL_MULTIPLE,
			}
		)
		self._last_plan = plan
	else
		-- Shed: keep last tick's plan alive rather than leaving bots with nothing.
		plan = self._last_plan
	end

	if plan then
		-- Always stamp against THIS tick. Replaying the plan's own absolute
		-- until_t would publish already-stale advice on a shed tick, so every bot
		-- would silently revert to vanilla during exactly the heavy wave that
		-- caused the shed.
		local ttl = config:get("tick_interval") * Ctl.TTL_MULTIPLE
		for bot_key, advice in pairs(plan.advice) do
			ETAL.blackboard:set_advice(bot_key, advice, t, ttl)
		end
		ETAL.blackboard:set_crew(plan.crew, t, ttl)
	end

	self._last_report = {
		bots = #roster.bots,
		threats = #threats.threats,
		focus = plan and plan.crew and plan.crew.focus_key or nil,
	}
end

function Ctl:report()
	local budget = ETAL.budget:report()
	return {
		gate_open = ETAL.gate:is_open(),
		gate_reason = ETAL.gate:reason(),
		ticks = self._ticks,
		bots = self._last_report.bots or 0,
		threats = self._last_report.threats or 0,
		focus = self._last_report.focus,
		patched = ETAL.patch:installed(),
		budget = budget,
	}
end

if ETAL then ETAL.controller = Ctl end

return Ctl
