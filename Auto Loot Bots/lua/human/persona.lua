-- Auto Loot Bots :: bot personas (v5 humanisation)
--
-- v4 bots are solvers. Given the same situation they all reach the same
-- conclusion at the same instant and execute it perfectly, which is why a crew of
-- them reads as machinery rather than teammates: four figures pivoting in unison
-- the frame a bag hits the floor.
--
-- A persona is the small bundle of numbers that makes one bot behave slightly
-- unlike another -- how quickly it reacts, how often it reconsiders, how loosely
-- it positions itself, how readily it dithers when two options are close. It is
-- not a personality system and it holds no opinions; it is the variation that
-- stops a crew moving as one organism.
--
-- DERIVED, NEVER STORED. A persona comes from the bot's own substream of the
-- per-heist generator (core/rng.lua), so the same heist gives the same bot the
-- same persona and a run stays replayable from a flight-recorder dump. Because
-- the streams are independent, a bot joining or dying mid-heist does not re-roll
-- anybody else's timing.
--
-- INTENSITY REACHES ZERO. `human_intensity` scales every value, and at 0 a
-- persona is all zeros -- which every consumer reads as "do not delay, do not
-- vary", i.e. exactly v4 behaviour. A dial that cannot reach off is a switch with
-- extra steps, and this one has to reach off for the feature to be tunable
-- rather than merely enable-able.
--
-- Pure Lua apart from reading the shared generator: it loads and runs headless.

local ALB = _G.AutoLootBots

ALB.persona = ALB.persona or {}
local P = ALB.persona

P._cache = P._cache or {}       -- bot key (raw) -> persona
P._intensity = P._intensity or nil  -- the intensity the cache was built at
P._count = P._count or 0

--============================================================================
-- construction (pure)
--============================================================================

-- Draw a persona from `stream`, scaled by `intensity` (0..1).
--
-- Every field is drawn at full intensity and then scaled, rather than drawn from
-- a narrowed range. That keeps the RELATIVE differences between bots constant as
-- the dial moves: turning humanisation down makes everyone crisper without
-- making them more alike, which is the behaviour a player expects from a slider.
--
-- The draw order is fixed and must stay fixed: changing it would give every bot a
-- different persona for the same heist and break replay.
function P.build(stream, intensity, C)
	C = C or {}
	intensity = intensity or 0
	if intensity < 0 then intensity = 0 end
	if intensity > 1 then intensity = 1 end

	local reaction = stream:range(C.human_reaction_min or 0.15, C.human_reaction_max or 0.6)
	local period = stream:range(C.human_period_min or 0.4, C.human_period_max or 1.2)
	local jitter = stream:range(0, C.human_jitter_max or 150)
	local hesitation = stream:range(0, C.human_hesitation_max or 0.15)
	local confirm = stream:range(0, C.human_confirm_max or 0.25)
	-- Where in its own re-evaluation cycle this bot starts. Without a per-bot
	-- phase, bots with similar periods would drift into lockstep and reconsider
	-- on the same scan again -- the exact synchronisation this layer exists to
	-- break.
	local phase = stream:next()

	local scaled_period = period * intensity
	return {
		reaction = reaction * intensity,      -- seconds before a decision is acted on
		period = scaled_period,               -- seconds between re-evaluations
		jitter = jitter * intensity,          -- destination offset radius (cm)
		hesitation = hesitation * intensity,  -- utility margin that reads as "close"
		confirm = confirm * intensity,        -- chance of a double-take before acting
		phase = phase * scaled_period,        -- extra delay before the FIRST re-look
	}
end

--============================================================================
-- the registry
--============================================================================

function P._intensity_now()
	local raw = (ALB.settings and ALB.settings.human_intensity) or 0
	local n = tonumber(raw) or 0
	return n / 100
end

-- The persona for `bot_key`, derived once and memoised for the heist.
--
-- `bot_key` is the raw engine key: used directly as the cache key (userdata is
-- perfectly good for that) and projected through tostring() only to name the
-- generator substream. It is never ordered.
function P:of(bot_key)
	local intensity = P._intensity_now()
	-- An options change must take effect live rather than serving personas drawn
	-- at the old setting for the rest of the heist.
	if self._intensity ~= intensity then
		self._cache = {}
		self._count = 0
		self._intensity = intensity
	end
	local p = self._cache[bot_key]
	if not p then
		local stream = ALB.rng and ALB.rng:stream(tostring(bot_key))
			or { range = function(_, lo) return lo end, next = function() return 0 end }
		p = P.build(stream, intensity, ALB.C)
		self._cache[bot_key] = p
		self._count = self._count + 1
	end
	return p
end

function P:forget(bot_key)
	if self._cache[bot_key] ~= nil then
		self._cache[bot_key] = nil
		self._count = self._count - 1
	end
end

function P:count() return self._count end

-- Drop every persona, so the next heist re-derives from its own seed.
function P:reset()
	self._cache = {}
	self._count = 0
	self._intensity = nil
end

return P
