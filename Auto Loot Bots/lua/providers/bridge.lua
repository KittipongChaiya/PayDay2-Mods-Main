-- Auto Loot Bots :: the combat bridge (v5.7)
--
-- The one place that decides when a bot stops hauling loot and starts being a
-- combat AI's problem, and when it comes back.
--
-- IT ONLY EXISTS WHEN SOMEBODY IS FIGHTING. If no external provider owns `engage`,
-- this manager does nothing at all -- no danger sampling, no suspension, no state.
-- That is what makes a stock install byte-for-byte the v5.6 behaviour: there is
-- nobody to hand a bot to, so nothing is ever taken away. Suspension is a
-- consequence of delegation, never a policy of its own.
--
-- WHO DECIDES. The provider gets first refusal through `wants_control(bot, state)`
-- -- it knows things Auto Loot Bots cannot, like whether this particular bot is
-- about to be flanked. Only if it does not implement that callback does the danger
-- policy below apply. Auto Loot Bots is guessing in that case and says so.
--
-- HYSTERESIS IS TWO THRESHOLDS, NOT A TIMER ON ONE. Suspension triggers above
-- `combat_suspend_danger` and release requires falling below the lower
-- `combat_resume_danger` AND staying there for `combat_resume_delay`. One
-- threshold would have a bot on the boundary start and stop hauling several times
-- a second, which looks far worse than either state.
--
-- THE CONTRACT IS ENFORCED HERE. A provider that keeps beating but sits on the
-- same bot past `combat_hold_max` has broken its side of the deal -- there is no
-- fight that long, and the bot is doing nothing while its bag goes nowhere. That
-- is recorded as a violation, which fails the provider through the ordinary
-- lifecycle and hands the bot back. Note what this is NOT: a timeout on healthy
-- operation. It is a breach that Auto Loot Bots can observe, and it is the only
-- kind of breach it can observe about how a provider uses a bot.

local ALB = _G.AutoLootBots

ALB.combat_bridge = ALB.combat_bridge or (ALB.Manager and ALB.Manager.new("combat_bridge"))
	or { name = "combat_bridge", enabled = true }
local BR = ALB.combat_bridge

BR._held = BR._held or {}    -- bot key -> { token, provider, since, calm_since }
BR._now = BR._now or 0

--============================================================================
-- pure policy (headless-testable)
--============================================================================

-- Should a bot at this danger be handed over? Above the suspend threshold, and
-- only then.
function BR.should_suspend(danger, threshold)
	return (danger or 0) >= (threshold or math.huge)
end

-- Has it been calm long enough to take the bot back?
--
-- Both conditions, deliberately: below the LOWER threshold, and for long enough.
-- A bot that resumed the instant danger dipped would spend a firefight walking two
-- steps toward a bag and turning round again.
function BR.should_resume(danger, resume_threshold, calm_for, delay)
	if (danger or 0) > (resume_threshold or 0) then return false end
	return (calm_for or 0) >= (delay or 0)
end

-- Has a provider held this bot longer than any real fight lasts?
function BR.held_too_long(held_for, limit)
	if not limit or limit <= 0 then return false end
	return (held_for or 0) > limit
end

--============================================================================
-- configuration
--============================================================================

function BR:_opts()
	local s = ALB.settings or {}
	local C = ALB.C or {}
	return {
		enabled = s.combat_suspend_logistics and true or false,
		suspend_danger = s.combat_suspend_danger or 2.5,
		resume_danger = C.combat_resume_danger or 1.2,
		resume_delay = s.combat_resume_delay or 2.0,
		hold_max = C.combat_hold_max or 30,
	}
end

-- The provider currently making combat decisions, or nil.
--
-- Ownership of `engage` is the definition: it is the capability that means "I
-- decide how to fight", and a mod that has not claimed it is not the thing bots
-- should be handed to, whatever else it does.
function BR:_combat_provider()
	local RG, CT = ALB.combat_ai, ALB.provider_contract
	if not (RG and CT) then return nil end
	local owner = RG:owner_of("engage")
	if not owner or owner == CT.BUILTIN_ID then return nil end
	return RG:provider(owner), owner
end

--============================================================================
-- handing over and taking back
--============================================================================

function BR:_danger_at(bot)
	if not ALB.danger then return 0 end
	local ok, d = pcall(function() return ALB.danger.at(bot:position()) end)
	return (ok and type(d) == "number") and d or 0
end

function BR:_key(bot)
	local ok, k = pcall(function() return bot:key() end)
	return ok and k or nil
end

-- Ask the provider whether it wants this bot. A provider with no opinion (no
-- callback) falls through to the danger policy; one that throws is answered as
-- "no" and takes a strike, because a provider we cannot ask is not one we should
-- hand a bot to.
function BR:_wants(provider, bot, danger, opts)
	if type(provider.wants_control) ~= "function" then
		return BR.should_suspend(danger, opts.suspend_danger)
	end
	local ok, res = ALB.provider_health:call(provider, "wants_control", bot, {
		danger = danger,
		level = ALB.danger and ALB.danger.level() or "safe",
		resume_point = ALB.suspension and ALB.suspension:resume_point(self:_key(bot))
			or { kind = "idle" },
	})
	if not ok then return false end
	return res and true or false
end

function BR:_suspend(bot, key, provider, owner)
	local point = ALB.suspension:resume_point(key)
	local token = ALB.suspension:request(key, {
		reason = "combat delegated to " .. tostring(owner),
		provider = owner,
		now = self._now,
	})
	if not token then return false end
	self._held[key] = {
		token = token, provider = owner, since = self._now, calm_since = nil,
	}
	ALB.provider_health:call(provider, "on_suspend", bot, point)
	ALB.logger:debug(ALB.logger.SUB.combat, { bot = key },
		"logistics suspended for %s (was: %s)", tostring(owner), tostring(point.kind))
	return true
end

function BR:_resume(bot, key, held, why)
	local provider = ALB.combat_ai and ALB.combat_ai:provider(held.provider) or nil
	ALB.suspension:release(held.token, self._now)
	self._held[key] = nil
	if provider then
		local point = ALB.suspension:resume_point(key)
		ALB.provider_health:call(provider, "on_resume", bot, point)
	end
	ALB.logger:debug(ALB.logger.SUB.combat, { bot = key },
		"logistics resumed after %.1fs (%s)", self._now - (held.since or self._now),
		tostring(why))
end

-- Is the provider still busy with this bot? A provider that says yes blocks the
-- resume however calm it has become -- it knows about the fight it is in and we
-- do not.
function BR:_busy(provider, bot)
	if not provider or type(provider.is_busy) ~= "function" then return false end
	local ok, res = ALB.provider_health:call(provider, "is_busy", bot)
	if not ok then return false end
	return res and true or false
end

--============================================================================
-- the tick
--============================================================================

-- Release every hold this manager is responsible for. Used when the combat
-- provider goes away for any reason -- there is nobody to be fighting on the bots'
-- behalf, so they must go straight back to work.
function BR:_release_all(why)
	local keys = {}
	for key in pairs(self._held) do keys[#keys + 1] = key end
	for i = 1, #keys do
		local held = self._held[keys[i]]
		if held then
			ALB.suspension:release(held.token, self._now)
			self._held[keys[i]] = nil
		end
	end
	if #keys > 0 then
		ALB.logger:info(ALB.logger.SUB.combat, nil,
			"released %d suspended bot(s): %s", #keys, tostring(why))
	end
	return #keys
end

function BR:tick(t)
	self._now = t or 0
	local provider, owner = self:_combat_provider()
	if not provider then
		-- Nobody is fighting on our behalf. This is the stock install, and also what
		-- a failed provider leaves behind.
		if next(self._held) then self:_release_all("no combat provider") end
		return
	end

	local opts = self:_opts()
	if not opts.enabled then
		if next(self._held) then self:_release_all("suspension switched off") end
		return
	end
	if not (ALB.suspension and ALB.bots) then return end

	local ok, bots = pcall(ALB.bots.all_bots)
	if not ok or type(bots) ~= "table" then return end

	for i = 1, #bots do
		local bot = bots[i]
		local key = self:_key(bot)
		if key ~= nil then
			ALB.util.try(function()
				self:_evaluate(bot, key, provider, owner, opts)
			end, "combat bridge")
		end
	end
end

function BR:_evaluate(bot, key, provider, owner, opts)
	local held = self._held[key]
	local danger = self:_danger_at(bot)

	if not held then
		if self:_wants(provider, bot, danger, opts) then
			self:_suspend(bot, key, provider, owner)
		end
		return
	end

	-- A provider that changed since we handed this bot over has no claim on it.
	if held.provider ~= owner then
		self:_resume(bot, key, held, "combat provider changed")
		return
	end

	-- Contract enforcement: no fight lasts this long, and the bot is doing nothing
	-- while its bag goes nowhere.
	if BR.held_too_long(self._now - (held.since or self._now), opts.hold_max) then
		ALB.provider_health:violate(owner, string.format(
			"held a bot for %.0fs without releasing it", self._now - held.since))
		ALB.logger:warn(ALB.logger.SUB.combat, { bot = key },
			"combat provider '%s' held this bot for %.0fs; taking it back",
			tostring(owner), self._now - held.since)
		self:_resume(bot, key, held, "held too long")
		return
	end

	if danger > opts.resume_danger then
		held.calm_since = nil
		return
	end
	held.calm_since = held.calm_since or self._now
	local calm_for = self._now - held.calm_since
	if not BR.should_resume(danger, opts.resume_danger, calm_for, opts.resume_delay) then
		return
	end
	if self:_busy(provider, bot) then
		-- Still fighting with it, whatever the danger field says. Reset the calm
		-- clock so the delay is served again once it really is finished.
		held.calm_since = nil
		return
	end
	self:_resume(bot, key, held, "calm")
end

--============================================================================
-- diagnostics + lifecycle
--============================================================================

function BR:held_count()
	local n = 0
	for _ in pairs(self._held) do n = n + 1 end
	return n
end

function BR:describe()
	local _, owner = self:_combat_provider()
	if not owner then return "no combat provider; logistics never suspended" end
	return string.format("%s is fighting; %d bot(s) suspended", tostring(owner),
		self:held_count())
end

function BR:_clear()
	self:_release_all("shutting down")
	self._held = {}
end

function BR:on_start() self._held = {} end
function BR:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(BR)
end

return BR
