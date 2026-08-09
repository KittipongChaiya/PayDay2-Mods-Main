-- Enhanced Team AI (loud) :: the blackboard
--
-- The single channel between the thinking layer and the engine wrappers, and
-- the reason the wrappers are affordable.
--
-- TeamAILogicIdle._get_priority_attention runs several times a second for every
-- bot, from four different logic states. If it did any reasoning, the mod would
-- be a frame-time problem no matter how good the reasoning was. So the
-- commander thinks once per tick and writes an advice record here; the wrapper
-- does one table lookup and one expiry comparison.
--
-- Every record carries its own expiry. A wrapper that fires while the controller
-- is shed, detached or simply between ticks then reads "no advice" and falls
-- straight through to vanilla, which is exactly the behaviour we want when the
-- thinking layer is not keeping up.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util

local BB = {
	_advice = {},
	_crew = nil,
}

--- Per-bot advice -----------------------------------------------------------

function BB:set_advice(bot_key, record, t, ttl)
	if bot_key == nil or type(record) ~= "table" then return false end
	record.written_t = t
	record.expires_t = t + (ttl or 0)
	self._advice[bot_key] = record
	return true
end

function BB:advice(bot_key, t)
	if bot_key == nil then return nil end
	local record = self._advice[bot_key]
	if not record then return nil end
	if t and t > record.expires_t then return nil end
	return record
end

function BB:keys()
	return U.sorted_keys(self._advice)
end

function BB:count()
	return U.count(self._advice)
end

-- Drop advice for every bot no longer in `live_keys`, so records do not
-- accumulate across a heist as bots die and respawn.
function BB:prune(live_keys)
	for _, key in ipairs(self:keys()) do
		if not live_keys[key] then self._advice[key] = nil end
	end
end

--- Crew-wide state ----------------------------------------------------------

function BB:set_crew(record, t, ttl)
	if type(record) ~= "table" then return false end
	record.written_t = t
	record.expires_t = t + (ttl or 0)
	self._crew = record
	return true
end

function BB:crew(t)
	local record = self._crew
	if not record then return nil end
	if t and t > record.expires_t then return nil end
	return record
end

function BB:clear()
	self._advice = {}
	self._crew = nil
end

if ETAL then ETAL.blackboard = BB end

return BB
