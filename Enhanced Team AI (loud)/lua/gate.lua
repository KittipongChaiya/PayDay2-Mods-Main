-- Enhanced Team AI (loud) :: the loud gate
--
-- The mod's defining constraint lives here, and nowhere else. Every other module
-- asks this one question and does nothing if the answer is no.
--
--   open  <=>  the mod is enabled
--         and  the budget has not detached us
--         and  we are the host
--         and  there is a group AI state to read
--         and  stealth is over          (not whisper_mode)
--         and  the alarm is actually up  (enemy_weapons_hot)
--
-- Both of the last two are required. Levels with no stealth phase start with
-- whisper_mode already false, so reading that alone would open the gate while
-- the crew is still walking in through the front door. And a heist can go
-- weapons-hot in a scripted way while stealth is still live. The conjunction is
-- the only honest test.
--
-- Transitions are driven by the engine's own enemy_weapons_hot listener -- the
-- same one TeamAIBrain registers -- plus a re-read on the controller tick that
-- is already running. There is no timer and no polling loop.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local E = ETAL.events

local G = {
	_open = false,
	_ever_opened = false,
	_reason = "not evaluated",
	_listener_key = "EnhancedTeamAILoud_gate",
	_listening = false,
}

-- Returns open, reason. The reason is what report() shows a player who is
-- wondering why nothing is happening.
function G:_assess()
	local config = ETAL.config
	if config and not config:get("enabled") then
		return false, "switched off in the mod options"
	end

	local budget = ETAL.budget
	if budget and budget:detached() then
		return false, "detached: the mod was costing more frame time than it is worth"
	end

	if not (_G.Network and Network:is_server()) then
		return false, "client: combat decisions are made on the host"
	end

	local ok, state = U.try("gate.state", function()
		local managers = _G.managers
		return managers and managers.groupai and managers.groupai:state() or nil
	end)
	if not ok or not state then
		return false, "no group AI state (not in a heist)"
	end

	local whisper, hot
	ok = U.try("gate.flags", function()
		whisper = state:whisper_mode()
		hot = state:enemy_weapons_hot()
	end)
	if not ok then
		return false, "group AI state could not be read"
	end

	if whisper then return false, "stealth is still live" end
	if not hot then return false, "no alarm yet (pre-alarm)" end

	return true, "loud"
end

-- Recompute, and announce a transition if there was one.
--
-- Contained, because of where this is called from: the enemy_weapons_hot
-- listener body runs inside GroupAIStateBase:_call_listeners, and an error
-- raised there aborts the remaining listeners on that event -- including
-- TeamAIBrain's own. The controller's per-tick call sits outside its own
-- U.try as well. Neither caller can be allowed to see an exception.
function G:evaluate(t)
	local ok, open, reason = U.try("gate.evaluate", function()
		return { self:_assess() }
	end)
	if not ok then return self._open end
	open, reason = open[1], open[2]
	self._reason = reason

	if open == self._open then return open end

	self._open = open

	if open then
		self._ever_opened = true
		if L then L:info(L.SUB.gate, "opened (%s)", reason) end
		if E then E:publish("loud_opened", t) end
	else
		if L then L:info(L.SUB.gate, "closed (%s)", reason) end
		if E then E:publish("loud_closed", t, reason) end
	end

	return open
end

function G:is_open() return self._open end
function G:listening() return self._listening end
function G:has_ever_opened() return self._ever_opened end
function G:reason() return self._reason end

-- Subscribe to the engine's own alarm event, so the gate flips the instant the
-- heist goes loud rather than up to one tick later.
function G:register_listener()
	if self._listening then return true end

	-- Having no group AI state is the NORMAL condition outside a heist, and this
	-- is reached during engine start-up long before one exists. It is not a
	-- failure and must not be signalled as one: SuperBLT reports a raise during
	-- its hook-file load phase as fatal even when a pcall has already caught it,
	-- so using error() to mean "not ready yet" kills the game on the loading
	-- screen. Return quietly; the controller tick retries.
	local ok, state = U.try("gate.groupai_state", function()
		local m = _G.managers
		return m and m.groupai and m.groupai:state() or nil
	end)
	if not ok or type(state) ~= "table" or not state.add_listener then
		return false
	end

	ok = U.try("gate.register_listener", function()
		state:add_listener(self._listener_key, { "enemy_weapons_hot" }, function()
			-- Everything in here is contained: this body executes inside the
			-- engine's own listener dispatch.
			U.try("gate.alarm_listener", function()
				local now = (_G.TimerManager and TimerManager:game():time()) or 0
				G:evaluate(now)
			end)
		end)
	end)

	self._listening = ok
	return ok
end

function G:unregister_listener()
	if not self._listening then return end
	U.try("gate.unregister_listener", function()
		local state = _G.managers and _G.managers.groupai and managers.groupai:state()
		if state and state.remove_listener then state:remove_listener(self._listener_key) end
	end)
	self._listening = false
end

function G:reset()
	self._open = false
	self._ever_opened = false
	self._reason = "not evaluated"
	self._listening = false
end

if ETAL then ETAL.gate = G end

return G
