-- Civilian Intelligence :: civilian memory
--
-- What a civilian saw or heard, and how strongly they still believe it. This is the
-- module that turns vanilla's "judge each alert alone" into "I have been hearing
-- things for a while now".
--
-- Three properties matter more than the arithmetic:
--   * it decays, so a false alarm wears off rather than leaving a civilian primed
--     for the rest of the heist;
--   * it is evaluated lazily, so the mod owns no timer and polls nothing;
--   * the record is FIXED SHAPE and BOUNDED, so a hundred civilians in a long heist
--     cost a predictable, constant amount of memory.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
CI.log = { debug = function() end, warn = function() end, info = function() end }
mock.load("core/util.lua")
mock.load("mind/memory.lua")
local M = CI.memory

local HL = 20 -- a readable half-life for these tests

local function count_keys(t)
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

--============================================================================
-- shape
--============================================================================

T.test("a new record is empty and knows when it was made", function()
	local r = M.new(100)
	for _, field in ipairs(M.FIELDS) do
		T.eq(M.value(r, field, 100, HL), 0, field .. " starts at zero")
	end
	T.eq(M.threat_age(r, 100), nil, "and nothing has been seen yet")
end)

T.test("the fields the rest of the mod reads all exist", function()
	local declared = {}
	for _, f in ipairs(M.FIELDS) do declared[f] = true end
	for _, f in ipairs({ "sight", "gunfire", "distress" }) do
		T.truthy(declared[f], "FIELDS is missing '" .. f .. "'")
	end
end)

T.test("the record stays a fixed size, however much it is told", function()
	-- The whole memory budget rests on this. A record that accumulated one entry per
	-- event would make a long heist unbounded. The two threat keys materialise the
	-- first time something is seen and never again, so the ceiling is the accumulator
	-- fields plus a small constant.
	local ceiling = #M.FIELDS + 3 -- last_t, threat_pos, threat_t
	local r = M.new(0)

	for i = 1, 1000 do
		M.observe(r, "gunfire", 1, i * 0.1, HL)
		M.mark_threat(r, { x = i }, i * 0.1)
	end
	T.lte(count_keys(r), ceiling, "the record never exceeds its fixed shape")

	local settled = count_keys(r)
	for i = 1001, 2000 do
		M.observe(r, "sight", 1, i * 0.1, HL)
		M.mark_threat(r, { x = i }, i * 0.1)
	end
	T.eq(count_keys(r), settled, "and it has stopped growing entirely")
end)

T.test("an unknown field is refused rather than silently created", function()
	local r = M.new(0)
	local size = count_keys(r)
	T.falsy(M.observe(r, "not_a_field", 5, 0, HL), "the write is refused")
	T.falsy(M.observe(r, nil, 5, 0, HL), "a nil field is refused")
	T.eq(count_keys(r), size, "and no key was added")
	T.eq(M.value(r, "not_a_field", 0, HL), 0, "reading an unknown field yields zero")
end)

--============================================================================
-- accumulation
--============================================================================

T.test("observing adds to the named field and nothing else", function()
	local r = M.new(0)
	M.observe(r, "gunfire", 3, 0, HL)
	T.near(M.value(r, "gunfire", 0, HL), 3, 1e-9, "gunfire took the value")
	T.eq(M.value(r, "sight", 0, HL), 0, "sight was not touched")
end)

T.test("repeated observation accumulates", function()
	local r = M.new(0)
	M.observe(r, "distress", 1, 0, HL)
	M.observe(r, "distress", 1, 0, HL)
	T.near(M.value(r, "distress", 0, HL), 2, 1e-9, "two events are worth two")
end)

T.test("accumulation is capped, so a firefight cannot produce an infinity", function()
	local r = M.new(0)
	for _ = 1, 10000 do M.observe(r, "gunfire", 5, 0, HL) end
	T.lte(M.value(r, "gunfire", 0, HL), M.MAX, "the accumulator saturates at its cap")
	T.gt(M.value(r, "gunfire", 0, HL), 0, "and is still meaningful")
end)

T.test("a negative or unusable amount cannot corrupt the record", function()
	local r = M.new(0)
	M.observe(r, "gunfire", 4, 0, HL)
	M.observe(r, "gunfire", -100, 0, HL)
	T.gte(M.value(r, "gunfire", 0, HL), 0, "the accumulator never goes negative")
	M.observe(r, "gunfire", 0 / 0, 0, HL)
	T.truthy(M.value(r, "gunfire", 0, HL) == M.value(r, "gunfire", 0, HL), "NaN never enters the record")
end)

--============================================================================
-- decay -- lazy, and exact at the half-life
--============================================================================

T.test("a value halves after exactly one half-life", function()
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	T.near(M.value(r, "sight", HL, HL), 0.5, 1e-9, "one half-life is exactly half")
	T.near(M.value(r, "sight", 2 * HL, HL), 0.25, 1e-9, "two half-lives is a quarter")
	T.near(M.value(r, "sight", 3 * HL, HL), 0.125, 1e-9, "three is an eighth")
end)

T.test("reading does not consume the memory", function()
	-- value() is a pure read: two reads at the same instant must agree, or the
	-- appraisal would depend on how many times it happened to look.
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	local a = M.value(r, "sight", 7, HL)
	local b = M.value(r, "sight", 7, HL)
	T.eq(a, b, "two reads at the same time agree")
end)

T.test("decay is monotone and reaches practically nothing", function()
	local r = M.new(0)
	M.observe(r, "gunfire", 10, 0, HL)
	local previous = math.huge
	for t = 0, 20 * HL, HL / 2 do
		local v = M.value(r, "gunfire", t, HL)
		T.lte(v, previous, "the value never rises on its own")
		T.gte(v, 0, "and never goes negative")
		previous = v
	end
	T.lt(M.value(r, "gunfire", 30 * HL, HL), 1e-6, "after long enough it is effectively forgotten")
end)

T.test("observing folds in the decay that happened first", function()
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	M.observe(r, "sight", 1, HL, HL)
	T.near(M.value(r, "sight", HL, HL), 1.5, 1e-9,
		"the old half plus the new whole -- not two whole ones")
end)

T.test("time running backwards cannot amplify a memory", function()
	-- A host rejoin, a paused timer, or another mod adjusting the clock must not
	-- turn decay into growth.
	local r = M.new(100)
	M.observe(r, "sight", 1, 100, HL)
	T.lte(M.value(r, "sight", 50, HL), 1, "reading in the past never exceeds the stored value")
	M.observe(r, "sight", 1, 50, HL)
	T.lte(M.value(r, "sight", 100, HL), 2, "and neither does observing in the past")
end)

T.test("an unusable time or half-life degrades instead of poisoning the record", function()
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	for _, bad in ipairs({ 0 / 0, math.huge, -math.huge }) do
		local v = M.value(r, "sight", bad, HL)
		T.truthy(v == v, "a bad time yields a real number")
		T.between(v, 0, M.MAX, "within range")
	end
	for _, bad in ipairs({ 0, -5, 0 / 0 }) do
		local v = M.value(r, "sight", 10, bad)
		T.truthy(v == v, "a bad half-life yields a real number")
		T.between(v, 0, M.MAX, "within range")
	end
end)

--============================================================================
-- the remembered threat position
--============================================================================

T.test("a threat position is remembered with its age", function()
	local r = M.new(0)
	local pos = { 1, 2, 3 }
	M.mark_threat(r, pos, 10)
	T.eq(r.threat_pos, pos, "the position is held")
	T.near(M.threat_age(r, 25), 15, 1e-9, "and its age is reported")
end)

T.test("a newer sighting replaces an older one", function()
	local r = M.new(0)
	M.mark_threat(r, { "old" }, 10)
	M.mark_threat(r, { "new" }, 20)
	T.eq(r.threat_pos[1], "new", "the most recent perception wins")
	T.near(M.threat_age(r, 20), 0, 1e-9, "and its age restarts")
end)

T.test("a stale sighting is not carried forward as if it were fresh", function()
	local r = M.new(0)
	M.mark_threat(r, { 1 }, 0)
	T.truthy(M.threat_fresh(r, 5, 30), "a recent sighting is fresh")
	T.falsy(M.threat_fresh(r, 500, 30), "an old one is not")
	T.falsy(M.threat_fresh(M.new(0), 0, 30), "and neither is one that never happened")
end)

T.test("a threat position without a real position is refused", function()
	local r = M.new(0)
	M.mark_threat(r, nil, 10)
	T.eq(r.threat_pos, nil, "nil is not a sighting")
	T.eq(M.threat_age(r, 20), nil, "and there is nothing to age")
end)

--============================================================================
-- snapshot
--============================================================================

T.test("snapshot decays every field at once for the appraisal", function()
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	M.observe(r, "gunfire", 2, 0, HL)
	local s = M.snapshot(r, HL, HL)
	T.near(s.sight, 0.5, 1e-9, "sight is decayed")
	T.near(s.gunfire, 1.0, 1e-9, "and so is gunfire")
	for _, field in ipairs(M.FIELDS) do
		T.neq(s[field], nil, "snapshot carries '" .. field .. "' so consumers need no nil checks")
	end
end)

T.test("a snapshot is a copy -- the appraisal cannot write back into memory", function()
	local r = M.new(0)
	M.observe(r, "sight", 1, 0, HL)
	local s = M.snapshot(r, 0, HL)
	s.sight = 999
	T.near(M.value(r, "sight", 0, HL), 1, 1e-9, "the record is untouched")
end)
