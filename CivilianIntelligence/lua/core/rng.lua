-- Civilian Intelligence :: seeded random source
--
-- Civilians must differ from one another -- otherwise a room of them reads as one
-- organism reacting in unison, which is the exact failure the mod exists to fix.
-- But that variation cannot come from `math.random`, for two independent reasons:
--
--   1. PAYDAY 2 shares ONE global Lua generator. Drawing from it shifts the
--      sequence the game itself consumes, so the mod would quietly perturb vanilla
--      behaviour everywhere else. (tests/test_boundary.lua asserts no module ever
--      calls it.)
--   2. It would make the mod irreproducible. A player reporting "civilians act
--      strangely on this heist" is only actionable if the same heist replays the
--      same way.
--
-- So this module owns its own generator, seeded once per heist from the level id.
--
-- ALGORITHM. Lehmer/MINSTD (16807, 2^31-1) evaluated with Schrage's trick, which
-- keeps every intermediate under 2^31 so it is EXACT in a double -- no `bit`
-- library, no overflow, identical results on every platform the game ships on. Its
-- statistical quality is modest by modern standards, which is fine: this drives
-- fractions of a second of hesitation and small trait offsets, not cryptography.
--
-- SUBSTREAMS. `stream(name)` derives an independent generator from the root seed
-- and the name. Drawing from one civilian's stream never advances another's, so a
-- civilian spawning, dying or being tied mid-heist does not re-roll everyone else's
-- personality. That independence is what makes the persona layer stable across the
-- churn of a real heist.
--
-- Pure Lua: it loads and runs under the headless test harness with no engine.

local CI = _G.CivilianIntelligence

CI.rng = CI.rng or {}
local R = CI.rng

local M = 2147483647          -- 2^31 - 1, the modulus (and the max seed)
local A = 16807               -- the multiplier
local Q, P = 127773, 2836     -- M/A and M%A, for Schrage's decomposition

R.seeded = R.seeded or false
R._state = R._state or 1
R._streams = R._streams or {}
R._root = R._root or 0

--============================================================================
-- the generator
--============================================================================

-- One Lehmer step on a bare state value. Kept as a local function (rather than a
-- method) because it is the hottest code in the module and is shared verbatim by
-- the root generator and every substream.
local function step(s)
	local hi = math.floor(s / Q)
	local lo = s - hi * Q            -- s % Q, without a second division
	s = A * lo - P * hi
	if s <= 0 then s = s + M end
	return s
end

-- Fold an arbitrary value into a valid seed in [1, M-1]. Strings go through a
-- djb2-style hash so that similar ids ("branchbank" / "branchbank_deluxe") land far
-- apart; numbers are just clamped into range. Never returns 0, which is the one
-- fixed point that would make the generator constant.
local function scramble(value)
	local h = 5381
	if type(value) == "number" then
		h = math.floor(math.abs(value)) % M
	else
		local s = tostring(value == nil and "ci" or value)
		for i = 1, #s do
			h = (h * 33 + s:byte(i)) % M
		end
	end
	h = h % (M - 1) + 1
	-- One step decorrelates seeds that differ only in their low bits, which is
	-- exactly the case for adjacent civilian unit keys.
	return step(h)
end

--============================================================================
-- the draw API, shared by the root generator and every substream
--============================================================================

-- Mixed into both the root table and each substream, so callers never need to know
-- which one they hold.
local API = {}

-- A float in [0, 1). The -1 keeps the result strictly below 1: the raw state is in
-- [1, M-1], so dividing by M-1 could otherwise reach exactly 1.0.
function API:next()
	self._state = step(self._state)
	return (self._state - 1) / (M - 1)
end

-- A float in [lo, hi). A reversed or empty interval yields `lo` rather than an
-- error: callers pass configured tuning values, and a mis-set option should degrade
-- to a fixed value, not break the civilian that read it.
function API:range(lo, hi)
	lo = lo or 0
	hi = hi or 1
	if hi <= lo then return lo end
	return lo + self:next() * (hi - lo)
end

-- An integer in [lo, hi], both bounds inclusive.
function API:int(lo, hi)
	lo = math.floor(lo or 0)
	hi = math.floor(hi or 0)
	if hi <= lo then return lo end
	return lo + math.floor(self:next() * (hi - lo + 1))
end

-- True with probability `p`. Out-of-range probabilities saturate instead of
-- erroring, and neither 0 nor 1 consumes a draw -- a certainty must not shift the
-- sequence, or enabling a feature would re-roll everything downstream of it.
function API:chance(p)
	p = p or 0
	if p <= 0 then return false end
	if p >= 1 then return true end
	return self:next() < p
end

-- `v` displaced by a uniform offset in [-radius, +radius]. Symmetric by
-- construction, which is what lets a timing spread widen the distribution without
-- moving its mean. A zero/absent radius is the identity and consumes no draw.
function API:jitter(v, radius)
	v = v or 0
	if not radius or radius == 0 then return v end
	radius = math.abs(radius)
	return v + (self:next() * 2 - 1) * radius
end

local function new_generator(seed)
	local g = { _state = scramble(seed) }
	for name, fn in pairs(API) do g[name] = fn end
	return g
end

for name, fn in pairs(API) do R[name] = fn end

--============================================================================
-- seeding + substreams
--============================================================================

-- Seed the root generator from a number. Drops every existing substream so they are
-- re-derived from the new root -- otherwise a reseed would leave civilians running
-- on the previous heist's personalities.
function R:seed(n)
	self._root = scramble(n)
	self._state = self._root
	self._streams = {}
	self.seeded = true
	return self._root
end

-- Seed from whatever identifies this heist (the level id). A nil value is accepted
-- and folded to a constant: a heist we cannot name still needs a generator, and a
-- fixed fallback is reproducible where a clock-based one is not.
function R:seed_from(value)
	return self:seed(scramble(value))
end

-- An independent generator for `name`, memoised so repeated calls during a heist are
-- free and a civilian keeps one personality throughout. Its seed mixes the root with
-- the name, so the pair (heist, civilian) fully determines the stream.
function R:stream(name)
	local key = tostring(name)
	local s = self._streams[key]
	if not s then
		s = new_generator(self._root + scramble(key))
		self._streams[key] = s
	end
	return s
end

function R:stream_count()
	local n = 0
	for _ in pairs(self._streams) do n = n + 1 end
	return n
end

-- Drop one stream -- a civilian that left the world. Bounds the memory the
-- generator holds across a long heist.
function R:forget(name)
	self._streams[tostring(name)] = nil
end

-- Back to the unseeded state (heist teardown / tests). An unseeded generator still
-- returns valid numbers -- it just is not tied to a particular heist.
function R:reset()
	self.seeded = false
	self._root = 0
	self._state = scramble("ci")
	self._streams = {}
end

if not R.seeded then R._state = scramble("ci") end

return R
