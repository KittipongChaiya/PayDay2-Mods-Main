-- Enhanced Team AI (loud) :: optional Auto Loot Bots integration
--
-- This mod is standalone and has no dependencies. But Auto Loot Bots exists,
-- drives bot objectives for loot logistics, and publishes a combat provider API
-- precisely so a combat mod can say "I own the fighting". If both are installed
-- and we stay silent, two mods steer one bot and both look broken.
--
-- So: if it is there and its API version is one we understand, register. If it
-- is absent, mismatched, or throws, log once and carry on alone. Nothing in the
-- rest of the mod may depend on any of this having happened.
--
-- We deliberately never claim `retreat` or `regroup`. Those are self-preservation
-- tied to a logistics lifecycle this mod does not model -- a bot that should back
-- off because it is carrying the last bag is Auto Loot Bots' call, not ours.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log

local I = {}

I.PROVIDER_ID = "enhanced_team_ai_loud"
I.SUPPORTED_API_VERSIONS = { [1] = true }
I.HEARTBEAT_INTERVAL = 2
I.ATTACH_RETRY_INTERVAL = 5

I.CAPABILITIES = {
	"engage",
	"target_selection",
	"suppression",
	"advanced_positioning",
	"combat_planning",
}

I._registered = false
I._last_beat_t = nil
I._next_attach_t = nil
I._reported = false

function I.registered() return I._registered end

local function combat_api()
	local alb = _G.AutoLootBots
	return alb and alb.combat_ai or nil
end

function I.attach()
	if I._registered then return true end

	local api = combat_api()
	if not api then return false end

	if not I.SUPPORTED_API_VERSIONS[api.api_version] then
		if L and not I._reported then
			I._reported = true
			L:info(L.SUB.interop, "Auto Loot Bots speaks combat API v%s, we speak v1: running standalone",
				tostring(api.api_version))
		end
		return false
	end

	local accepted = false
	U.try("interop.register", function()
		accepted = api:register_provider({
			id = I.PROVIDER_ID,
			name = "Enhanced Team AI (loud)",
			api_version = 1,
			capabilities = I.CAPABILITIES,

			-- The bot is ours to fight with; we never take it off its job.
			wants_control = function()
				local gate = ETAL.gate
				return gate and gate:is_open() or false
			end,

			is_busy = function(bot)
				local gate = ETAL.gate
				if not (gate and gate:is_open()) or not bot then return false end
				local ok, key = U.try("interop.is_busy", function() return bot:key() end)
				if not ok then return false end
				-- The time argument is not optional: BB:advice skips the expiry
				-- check entirely when it is nil, so an expired record would keep
				-- reporting the bot busy and the other mod would never reclaim it.
				local now = (_G.TimerManager and TimerManager:game():time()) or 0
				return ETAL.blackboard:advice(key, now) ~= nil
			end,
		}) and true or false
	end)

	I._registered = accepted
	if L then
		if accepted then
			L:info(L.SUB.interop, "registered as a combat provider for Auto Loot Bots")
		elseif not I._reported then
			I._reported = true
			L:info(L.SUB.interop, "Auto Loot Bots declined the registration: running standalone")
		end
	end

	return accepted
end

-- Liveness only. Silence past Auto Loot Bots' timeout hands the bots back, which
-- is the correct outcome if this mod has stopped ticking.
--
-- This also carries the retry for attach(). BLT load order is not guaranteed, so
-- a single attempt at hook-load time would permanently miss a partner mod that
-- had not published its API yet -- and both mods would then steer the same bots,
-- which is the exact failure this module exists to prevent.
function I.heartbeat(t)
	if not I._registered then
		if I._next_attach_t and t < I._next_attach_t then return false end
		I._next_attach_t = t + I.ATTACH_RETRY_INTERVAL
		if not I.attach() then return false end
	end
	if I._last_beat_t and (t - I._last_beat_t) < I.HEARTBEAT_INTERVAL then return false end

	local api = combat_api()
	if not api or not api.heartbeat then return false end

	I._last_beat_t = t
	U.try("interop.heartbeat", function() api:heartbeat(I.PROVIDER_ID) end)
	return true
end

function I.reset()
	I._registered = false
	I._last_beat_t = nil
	I._next_attach_t = nil
	I._reported = false
end

if ETAL then ETAL.interop = I end

return I
