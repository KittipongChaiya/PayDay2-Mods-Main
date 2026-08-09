-- Civilian Intelligence :: civilian personality
--
-- Vanilla civilians are a single behaviour with a random number in front of it.
-- Given the same alert at the same distance they all reach the same conclusion on
-- the same distribution, which is why a room of them reads as one organism twitching
-- rather than as people.
--
-- A persona is the small bundle of numbers that makes one civilian behave slightly
-- unlike another. It is not a personality system and holds no opinions; it is the
-- variation that breaks the unison.
--
--   nerve        how much evidence they need before they believe it
--   compliance   how readily they obey a shout
--   initiative    how quickly they act on what they have concluded
--   sociability  how much a neighbour's fear moves them
--   resolve      whether they stay hidden or run for the exit
--
-- Each is in [-1, 1], zero being "exactly average". Consumers read them as
-- modifiers, never as commands.
--
-- DERIVED, NEVER STORED. A persona comes from the civilian's own substream of the
-- per-heist generator (core/rng.lua), so the same heist gives the same civilian the
-- same personality and a run stays reproducible. Because the streams are
-- independent, a civilian dying or spawning mid-heist does not re-roll anybody
-- else's.
--
-- UNBIASED. Every trait is drawn symmetrically about zero, so the AVERAGE civilian
-- is exactly the vanilla civilian. The mod widens the spread of behaviour without
-- moving its centre -- which is what lets it claim not to be a balance change.
--
-- VARIATION REACHES ZERO. At 0 every persona is all zeros, which every consumer
-- reads as "behave exactly as vanilla would". A dial that cannot reach off is a
-- switch with extra steps.
--
-- Pure apart from reading the mod's own generator: no engine, no globals.

local CI = _G.CivilianIntelligence
local U = CI.util

local P = {}
CI.persona = P

P.TRAITS = { "nerve", "compliance", "initiative", "sociability", "resolve" }

-- Two layers. `_raw` holds each civilian's personality at full strength, drawn once
-- and never redrawn; `_scaled` holds it at the current variation. Moving the dial
-- drops only the scaled layer, so a civilian keeps the SAME personality at a
-- different intensity rather than becoming a different person.
P._raw = {}
P._scaled = {}
P._variation = nil
P._count = 0

function P.neutral()
	local p = {}
	for _, trait in ipairs(P.TRAITS) do p[trait] = 0 end
	return p
end

-- Draw a persona from `stream`, scaled by `variation` (0..1).
--
-- Every trait is drawn at full strength and then scaled, rather than drawn from a
-- narrowed range. That keeps the RELATIVE differences between civilians constant as
-- the dial moves: turning variation down makes everyone blander, not different
-- people.
function P.build(stream, variation)
	local v = U.clamp(variation, 0, 1)

	-- A neutral persona needs no draws, and taking them anyway would mean that
	-- moving the dial off zero re-rolled every civilian downstream in the stream.
	if v <= 0 then return P.neutral() end
	if type(stream) ~= "table" or type(stream.next) ~= "function" then return P.neutral() end

	local p = {}
	for _, trait in ipairs(P.TRAITS) do
		-- Uniform in [-1, 1): symmetric about zero by construction, which is the
		-- whole basis of the unbiasedness claim above.
		local ok, raw = U.try(function() return stream:next() end)
		p[trait] = ok and U.clamp((U.num(raw, 0.5) * 2 - 1) * v, -1, 1) or 0
	end
	return p
end

-- The persona for one civilian, memoised so repeated appraisals during a heist are
-- free and the civilian keeps one personality throughout.
--
-- The full-strength draw happens exactly once per civilian. Anything else would make
-- a persona depend on how many times it had been asked for -- the generator's
-- streams advance -- so moving the variation dial would hand the civilian a
-- different personality instead of the same one turned down.
function P.for_key(key, variation)
	local v = U.clamp(variation, 0, 1)
	if P._variation ~= v then
		P._scaled = {}
		P._variation = v
	end

	local id = tostring(key)
	local cached = P._scaled[id]
	if cached then return cached end

	local raw = P._raw[id]
	if not raw then
		local rng = CI.rng
		raw = P.build(rng and U.call(rng, "stream", id) or nil, 1)
		P._raw[id] = raw
		P._count = P._count + 1
	end

	local scaled = {}
	for _, trait in ipairs(P.TRAITS) do scaled[trait] = raw[trait] * v end
	P._scaled[id] = scaled
	return scaled
end

-- Drop one civilian's persona -- it left the world. Paired with the registry's
-- amortised cleanup, this is what bounds the cache across a long heist.
function P.forget(key)
	local id = tostring(key)
	if P._raw[id] then
		P._raw[id] = nil
		P._count = P._count - 1
	end
	P._scaled[id] = nil
end

function P.count() return P._count end

-- Heist teardown: forget everyone. The next heist reseeds the generator, so keeping
-- these would mean civilians running on the previous heist's personalities.
function P.reset()
	P._raw = {}
	P._scaled = {}
	P._count = 0
	P._variation = nil
end
