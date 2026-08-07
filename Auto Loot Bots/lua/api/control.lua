-- Auto Loot Bots :: the public control API (v5.7)
--
-- The write half of the supported surface. It is deliberately tiny, and it can
-- only ever do one thing: ask Auto Loot Bots to stop driving a bot, and let it
-- start again.
--
-- WHAT IS NOT HERE, AND WHY. There is no way through this API to cancel a loot
-- job, release a reservation, retarget a delivery, fail an interaction or move a
-- bag. Those are Auto Loot Bots' own state, and a combat AI that could reach them
-- would be able to lose a bag or strand a drill in ways nothing could account for
-- afterwards. The only thing a combat AI needs is for us to let go of a bot while
-- it fights with it -- so that is the only thing offered.
--
-- SUSPENSION IS ACCOUNTED FOR, NOT ASSERTED. Every request returns a token and
-- every token records who asked. That is what makes the guarantee in
-- providers/health.lua possible: when a provider stops answering, exactly its
-- holds are released and every bot it was sitting on goes straight back to work
-- with its bag, its reservation and its interaction claim intact.
--
-- Suspension is REFERENCE COUNTED. Releasing your token does not resume a bot
-- somebody else is also holding, and holding a bot twice does not require you to
-- release it twice -- each token stands alone.

local ALB = _G.AutoLootBots

ALB.api = ALB.api or {}
local API = ALB.api

local function key_of(unit)
	if API._key_of then return API._key_of(unit) end
	if unit == nil then return nil end
	local ok, k = pcall(function() return unit:key() end)
	if ok then return k end
	return nil
end

local function now_of(opts)
	if opts and type(opts.now) == "number" then return opts.now end
	local ok, t = pcall(function() return TimerManager:game():time() end)
	return (ok and type(t) == "number") and t or 0
end

--============================================================================
-- suspending
--============================================================================

-- Ask Auto Loot Bots to stop driving `unit`.
--
-- While suspended the bot takes no new loot work, is not re-pointed at a drop-off,
-- is not given a repositioning objective, and its interaction instance -- if it has
-- one -- is held still with its reservation intact and its timeouts frozen. What it
-- is currently carrying stays carried.
--
--   opts.reason    a short string; it appears in logs and the debug dump
--   opts.provider  your provider id -- REQUIRED in practice, because it is what
--                  lets Auto Loot Bots clean up after you if you stop responding
--   opts.now       game time, if you have it; otherwise it is read for you
--
-- Returns a token to release later, or nil if the unit could not be identified.
function API.request_suspend(unit, opts)
	local raw = key_of(unit)
	if raw == nil then return nil end
	if not (ALB.suspension and ALB.suspension.request) then return nil end
	opts = opts or {}
	local ok, token = pcall(function()
		return ALB.suspension:request(raw, {
			reason = opts.reason or "external combat AI",
			provider = opts.provider,
			now = now_of(opts),
		})
	end)
	return ok and token or nil
end

-- Suspend the whole crew at once, without having to enumerate it. Use for a
-- situation that is about the room rather than about one bot -- an assault wave, a
-- cleared-out escape route.
function API.suspend_crew(opts)
	if not (ALB.suspension and ALB.suspension.request) then return nil end
	opts = opts or {}
	local ok, token = pcall(function()
		return ALB.suspension:request(ALB.suspension.CREW, {
			reason = opts.reason or "external combat AI",
			provider = opts.provider,
			now = now_of(opts),
		})
	end)
	return ok and token or nil
end

-- Hand a bot back. Returns true if the token was live.
--
-- Resuming is not instantaneous by design: the bot rejoins the pool on the next
-- scan and the loot layer re-issues from its resume point, exactly as it does
-- after vanilla combat interrupts a delivery.
function API.release_suspend(token, opts)
	if not (ALB.suspension and ALB.suspension.release) then return false end
	local ok, released = pcall(function()
		return ALB.suspension:release(token, now_of(opts))
	end)
	return (ok and released) and true or false
end

-- Release everything you are holding. A provider shutting down cleanly should call
-- this; a provider that crashes has it called on its behalf by the health monitor.
function API.release_all_for(provider_id, opts)
	if not (ALB.suspension and ALB.suspension.release_by_provider) then return 0 end
	local ok, n = pcall(function()
		return ALB.suspension:release_by_provider(provider_id, now_of(opts))
	end)
	return (ok and n) or 0
end

-- Is this bot suspended, and by whom? Also true for a bot covered by a crew-wide
-- suspension somebody else asked for.
function API.is_suspended(unit)
	local raw = key_of(unit)
	if raw == nil then return false end
	if not (ALB.suspension and ALB.suspension.is_suspended) then return false end
	local ok, yes, reason, provider = pcall(function()
		return ALB.suspension:is_suspended(raw)
	end)
	if not ok then return false end
	return yes and true or false,
		reason and tostring(reason) or nil,
		provider and tostring(provider) or nil
end

-- How many holds are live in total, for diagnostics and for a provider that wants
-- to check it has not leaked one.
function API.suspension_count()
	if not (ALB.suspension and ALB.suspension.count) then return 0 end
	local ok, n = pcall(function() return ALB.suspension:count() end)
	return (ok and n) or 0
end

return API
