-- Auto Loot Bots :: unit tests for the seeded random source (v5)
--
-- The whole humanisation layer rests on this module being deterministic: same
-- heist, same inputs, same behaviour -- otherwise a reported bug cannot be
-- reproduced from the flight recorder. These tests pin that contract down, plus
-- the harder one: drawing from one bot's stream must never shift another's, so
-- adding or losing a bot mid-heist does not re-roll everybody else.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/rng.lua")
	return _G.AutoLootBots
end

local function draw(stream, n)
	local out = {}
	for i = 1, n do out[i] = stream:next() end
	return out
end

local function same(a, b)
	if #a ~= #b then return false end
	for i = 1, #a do if a[i] ~= b[i] then return false end end
	return true
end

--== determinism =============================================================

T.test("the same seed produces the same sequence", function()
	local ALB = load()
	ALB.rng:seed(12345)
	local first = draw(ALB.rng, 20)
	ALB.rng:seed(12345)
	local second = draw(ALB.rng, 20)
	T.truthy(same(first, second), "identical seeds must replay identically")
end)

T.test("different seeds produce different sequences", function()
	local ALB = load()
	ALB.rng:seed(12345)
	local a = draw(ALB.rng, 20)
	ALB.rng:seed(999)
	local b = draw(ALB.rng, 20)
	T.falsy(same(a, b), "different seeds must diverge")
end)

T.test("seed_from hashes a string to a stable seed", function()
	local ALB = load()
	ALB.rng:seed_from("branchbank")
	local a = draw(ALB.rng, 10)
	ALB.rng:seed_from("branchbank")
	local b = draw(ALB.rng, 10)
	T.truthy(same(a, b), "the same string must give the same stream")
	ALB.rng:seed_from("firestarter")
	local c = draw(ALB.rng, 10)
	T.falsy(same(a, c), "different strings must give different streams")
end)

T.test("seed_from accepts a nil level id without erroring", function()
	local ALB = load()
	ALB.rng:seed_from(nil)
	T.truthy(ALB.rng.seeded)
	local v = ALB.rng:next()
	T.truthy(v >= 0 and v < 1)
end)

--== the output contract =====================================================

T.test("next stays in [0,1) over a long run", function()
	local ALB = load()
	ALB.rng:seed(7)
	for _ = 1, 5000 do
		local v = ALB.rng:next()
		T.truthy(v >= 0 and v < 1, "out of range: " .. tostring(v))
	end
end)

T.test("next never repeats immediately and covers both halves of the range", function()
	local ALB = load()
	ALB.rng:seed(7)
	local lo, hi, prev, repeats = 0, 0, nil, 0
	for _ = 1, 2000 do
		local v = ALB.rng:next()
		if v < 0.5 then lo = lo + 1 else hi = hi + 1 end
		if v == prev then repeats = repeats + 1 end
		prev = v
	end
	T.eq(repeats, 0, "consecutive draws must differ")
	T.truthy(lo > 700 and hi > 700, "distribution is badly skewed: " .. lo .. "/" .. hi)
end)

T.test("range returns values within the requested bounds", function()
	local ALB = load()
	ALB.rng:seed(3)
	for _ = 1, 500 do
		local v = ALB.rng:range(0.15, 0.6)
		T.truthy(v >= 0.15 and v < 0.6, "out of range: " .. tostring(v))
	end
end)

T.test("range with a reversed or empty interval returns the low bound", function()
	local ALB = load()
	ALB.rng:seed(3)
	T.eq(ALB.rng:range(5, 5), 5)
	T.eq(ALB.rng:range(9, 2), 9)
end)

T.test("int returns integers inclusive of both bounds", function()
	local ALB = load()
	ALB.rng:seed(11)
	local seen = {}
	for _ = 1, 800 do
		local v = ALB.rng:int(1, 3)
		T.eq(v, math.floor(v), "must be an integer")
		T.truthy(v >= 1 and v <= 3, "out of range: " .. tostring(v))
		seen[v] = true
	end
	T.truthy(seen[1] and seen[2] and seen[3], "both bounds must be reachable")
end)

T.test("chance is certain at 1, impossible at 0, and roughly fair in between", function()
	local ALB = load()
	ALB.rng:seed(5)
	for _ = 1, 50 do
		T.truthy(ALB.rng:chance(1))
		T.falsy(ALB.rng:chance(0))
		T.falsy(ALB.rng:chance(-1))
		T.truthy(ALB.rng:chance(2))
	end
	local hits = 0
	for _ = 1, 4000 do if ALB.rng:chance(0.25) then hits = hits + 1 end end
	T.truthy(hits > 800 and hits < 1200, "expected ~1000 hits in 4000, got " .. hits)
end)

T.test("jitter stays within the radius and averages near the input", function()
	local ALB = load()
	ALB.rng:seed(5)
	local total = 0
	for _ = 1, 2000 do
		local v = ALB.rng:jitter(100, 20)
		T.truthy(v >= 80 and v <= 120, "outside radius: " .. tostring(v))
		total = total + v
	end
	T.near(total / 2000, 100, 2)
end)

T.test("jitter with a zero radius is the identity", function()
	local ALB = load()
	ALB.rng:seed(5)
	T.eq(ALB.rng:jitter(42, 0), 42)
	T.eq(ALB.rng:jitter(42, nil), 42)
end)

--== substreams ==============================================================

T.test("a named stream is stable for the same root seed", function()
	local ALB = load()
	ALB.rng:seed(2024)
	local a = draw(ALB.rng:stream("bot-1"), 10)
	ALB.rng:seed(2024)
	local b = draw(ALB.rng:stream("bot-1"), 10)
	T.truthy(same(a, b), "same root seed + same name must replay identically")
end)

T.test("different stream names diverge", function()
	local ALB = load()
	ALB.rng:seed(2024)
	local a = draw(ALB.rng:stream("bot-1"), 10)
	local b = draw(ALB.rng:stream("bot-2"), 10)
	T.falsy(same(a, b), "distinct names must give distinct streams")
end)

T.test("drawing from one stream does not shift another", function()
	-- The point of substreams: a bot joining, dying or being cut out mid-heist
	-- must not re-roll every other bot's persona and timing.
	local ALB = load()
	ALB.rng:seed(2024)
	local alone = draw(ALB.rng:stream("bot-2"), 10)

	ALB.rng:seed(2024)
	draw(ALB.rng:stream("bot-1"), 37)      -- a busy neighbour
	draw(ALB.rng, 53)                       -- and heavy use of the root stream
	local after = draw(ALB.rng:stream("bot-2"), 10)

	T.truthy(same(alone, after), "streams must be independent")
end)

T.test("stream returns the same object for the same name", function()
	local ALB = load()
	ALB.rng:seed(1)
	T.eq(ALB.rng:stream("bot-1"), ALB.rng:stream("bot-1"))
end)

T.test("a stream carries the full draw API", function()
	local ALB = load()
	ALB.rng:seed(1)
	local s = ALB.rng:stream("bot-1")
	T.truthy(s:next() >= 0)
	T.truthy(s:range(1, 2) >= 1)
	T.eq(s:int(4, 4), 4)
	T.truthy(s:chance(1))
	T.eq(s:jitter(7, 0), 7)
end)

T.test("reseeding rebuilds the substreams rather than reusing stale state", function()
	local ALB = load()
	ALB.rng:seed(100)
	local first = draw(ALB.rng:stream("bot-1"), 5)
	ALB.rng:seed(200)
	local second = draw(ALB.rng:stream("bot-1"), 5)
	T.falsy(same(first, second), "a new root seed must re-derive every substream")
end)

--== unseeded + reset ========================================================

T.test("an unseeded generator still returns valid numbers", function()
	local ALB = load()
	T.falsy(ALB.rng.seeded)
	local v = ALB.rng:next()
	T.truthy(v >= 0 and v < 1)
end)

T.test("reset clears the seed and every substream", function()
	local ALB = load()
	ALB.rng:seed(42)
	ALB.rng:stream("bot-1")
	ALB.rng:reset()
	T.falsy(ALB.rng.seeded)
	T.eq(ALB.rng:stream_count(), 0)
end)

--== the hard rule: never touch the game's global generator ==================

T.test("no mod module calls math.random or math.randomseed", function()
	-- PAYDAY 2 shares one global Lua RNG. Drawing from it would shift the
	-- sequence the game itself consumes, so mod randomness must be self-owned.
	local offenders = {}
	local root = _G.__ALB_ROOT or "."
	-- init.lua is the authoritative list of shipped modules, so deriving the scan
	-- from it keeps this test honest as v5 adds files -- no manifest to forget.
	local init = io.open(root .. "/lua/init.lua", "r")
	T.truthy(init, "could not read init.lua")
	local body = init:read("*a")
	init:close()
	local files = {}
	for rel in body:gmatch('load_module%("([^"]+)"%)') do files[#files + 1] = rel end
	T.truthy(#files > 20, "only found " .. #files .. " modules -- the scan would be vacuous")
	for _, rel in ipairs(files) do
		local f = io.open(root .. "/lua/" .. rel, "r")
		if f then
			local source = f:read("*a")
			f:close()
			-- Strip line comments before scanning: modules are allowed to *discuss*
			-- the global generator (core/rng.lua explains at length why it exists),
			-- they are only forbidden from calling it.
			local code = source:gsub("%-%-[^\n]*", "")
			if code:find("math%.random") then
				offenders[#offenders + 1] = rel
			end
		end
	end
	T.eq(#offenders, 0, "these modules use the game's global RNG: " ..
		table.concat(offenders, ", "))
end)
