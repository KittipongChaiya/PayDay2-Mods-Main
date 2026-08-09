-- Civilian Intelligence :: civilian memory
--
-- What one civilian saw or heard, and how strongly they still believe it. Vanilla
-- judges each alert entirely on its own -- a shot heard now is identical to a shot
-- heard by someone who has been listening to gunfire for a minute. This is the
-- record that makes the difference.
--
-- LAZY DECAY. Nothing here runs on a timer. A value is stored with the time it was
-- last touched, and every read computes `stored * 0.5 ^ (elapsed / half_life)` on
-- the spot. That is why the mod owns no update loop and polls nothing: a civilian
-- who perceives nothing costs exactly nothing.
--
-- FIXED SHAPE, BOUNDED VALUE. The record has a constant set of fields and never
-- grows one, and every accumulator saturates at MAX. A hundred civilians in a long
-- heist therefore cost a predictable, constant amount of memory, and no amount of
-- gunfire can produce an infinity that would poison the appraisal downstream.
--
-- Pure: no engine, no globals, no I/O, no randomness.

local CI = _G.CivilianIntelligence
local U = CI.util

local M = {}
CI.memory = M

-- The percept categories a civilian accumulates belief in. Each is fed by exactly
-- one kind of evidence, so the appraisal can weight them independently -- seeing
-- something yourself is not the same kind of knowledge as hearing someone shout.
--
-- There is no `corpse` channel. It was fed by CopBrain:clbk_attention_notice_corpse,
-- which despite its name is the notice callback of the `civ_enemy_cbt` attention
-- setting (attentiontweakdata.lua:292-295) -- a LIVE enemy at up to 8000 range, not a
-- body -- and fires repeatedly on the notice-progress ramp
-- (coplogicbase.lua:677-679). The feature was built on a misreading of a vanilla
-- misnomer and has been removed rather than repaired.
M.FIELDS = { "sight", "gunfire", "distress" }

-- The ceiling on any one accumulator. High enough that ordinary evidence never
-- reaches it, low enough that it can never become an infinity.
M.MAX = 20

-- Below this a memory is treated as gone. Prevents an endless tail of
-- denormal-sized numbers from keeping a record "active" forever.
local EPSILON = 1e-6

local function is_field(name)
	if type(name) ~= "string" then return false end
	for _, f in ipairs(M.FIELDS) do
		if f == name then return true end
	end
	return false
end

function M.new(t)
	local r = {
		threat_pos = nil,
		threat_t = nil,
		last_t = U.num(t, 0),
	}
	for _, field in ipairs(M.FIELDS) do r[field] = 0 end
	return r
end

-- The decay multiplier for `elapsed` seconds. Elapsed time is clamped at zero: a
-- host rejoin or a paused timer can make a later read carry an earlier time, and
-- that must never turn decay into growth.
local function factor(elapsed, half_life)
	elapsed = U.num(elapsed, 0)
	half_life = U.num(half_life, 0)
	if elapsed <= 0 then return 1 end
	if half_life <= 0 then return 0 end   -- no memory at all is the safe reading
	return 0.5 ^ (elapsed / half_life)
end

-- The decayed value of one field at time `t`. A pure read: calling it twice at the
-- same instant gives the same answer, so an appraisal never depends on how many
-- times it happened to look.
function M.value(record, field, t, half_life)
	if type(record) ~= "table" or not is_field(field) then return 0 end
	local stored = U.num(record[field], 0)
	if stored <= EPSILON then return 0 end

	local v = stored * factor(U.num(t, record.last_t) - U.num(record.last_t, 0), half_life)
	if not U.is_finite(v) or v <= EPSILON then return 0 end
	return v
end

-- Every field decayed to `t`, as a plain copy. This is what the appraisal consumes;
-- a copy so it cannot write back into the memory it is judging.
function M.snapshot(record, t, half_life)
	local s = {}
	for _, field in ipairs(M.FIELDS) do
		s[field] = M.value(record, field, t, half_life)
	end
	return s
end

-- Fold decay in up to `t`, then add `amount`. Returns the new value, or false when
-- the write was refused -- an unknown field is a caller bug, not a new memory slot.
function M.observe(record, field, amount, t, half_life)
	if type(record) ~= "table" or not is_field(field) then return false end

	local now = U.num(t, record.last_t)
	local decayed = M.value(record, field, now, half_life)

	local add = U.num(amount, 0)
	if add < 0 then add = 0 end   -- evidence only ever accumulates; it never subtracts

	local total = decayed + add
	if not U.is_finite(total) then total = decayed end
	if total > M.MAX then total = M.MAX end

	-- Every field shares one timestamp, so they must all be brought forward
	-- together -- otherwise the untouched ones would silently stop decaying.
	for _, f in ipairs(M.FIELDS) do
		if f ~= field then record[f] = M.value(record, f, now, half_life) end
	end
	record[field] = total
	record.last_t = math.max(U.num(record.last_t, now), now)

	return total
end

--============================================================================
-- the remembered threat position
--============================================================================
-- Where the civilian last perceived something dangerous. This is the ONLY position
-- the mod ever acts on, and it is only ever written from something vanilla's own
-- detection or alert system already delivered -- never from a scan of the world.

function M.mark_threat(record, pos, t)
	if type(record) ~= "table" or pos == nil then return false end
	record.threat_pos = pos
	record.threat_t = U.num(t, record.last_t)
	return true
end

-- Seconds since the threat was perceived, or nil if nothing ever was.
function M.threat_age(record, t)
	if type(record) ~= "table" or record.threat_t == nil then return nil end
	local age = U.num(t, record.threat_t) - record.threat_t
	if age < 0 then return 0 end
	return age
end

-- Whether the remembered position is recent enough to still be worth avoiding.
-- A civilian who saw someone forty seconds ago does not know where they are now,
-- and pretending otherwise would be exactly the omniscience the mod forbids.
function M.threat_fresh(record, t, max_age)
	local age = M.threat_age(record, t)
	if age == nil then return false end
	return age <= U.num(max_age, 0)
end

-- True when the record holds nothing worth keeping. The registry uses this to drop
-- civilians that have calmed down completely, which is what bounds its size.
function M.is_empty(record, t, half_life)
	if type(record) ~= "table" then return true end
	for _, field in ipairs(M.FIELDS) do
		if M.value(record, field, t, half_life) > 0 then return false end
	end
	return record.threat_t == nil
end
