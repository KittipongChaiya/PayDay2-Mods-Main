-- Civilian Intelligence :: the civilian registry
--
-- One memory record per civilian, held outside the engine's own tables. Nothing is
-- attached to `data` or `internal_data`: those belong to vanilla and to any other mod
-- that hooks the same logic, and writing into them is how two mods quietly corrupt
-- each other. The mod's state lives here, keyed by unit key, and is disposed of here.
--
-- DISPOSAL IS THE HARD PART. A heist can spawn hundreds of civilians. A registry
-- that only ever grew would be a slow leak, showing up as a stutter an hour into a
-- long game -- the kind of bug that is almost impossible to attribute.
--
-- So cleanup is AMORTISED. Every event advances a cursor by one and inspects exactly
-- that entry, dropping it if the civilian has left the world or has forgotten
-- everything it knew. Cost is O(1) per event, the whole registry gets covered over
-- time, and the mod still owns no timer and polls nothing.
--
-- The key/order pair below is what makes that O(1): a map for lookup, an array for
-- the cursor, and removal by swapping with the last element.

local CI = _G.CivilianIntelligence
local U = CI.util
local M = CI.memory

local G = {}
CI.registry = G

local entries = {}   -- key -> { mem, unit, key, idx }
local order = {}     -- idx -> key
local cursor = 0
local count = 0

function G.reset()
	entries = {}
	order = {}
	cursor = 0
	count = 0
end

function G.count() return count end

function G.get(key)
	if key == nil then return nil end
	return entries[key]
end

-- The record for a civilian, created on first sight. `unit` is kept so the sweep can
-- ask whether it is still in the world; it is never used to look anything up.
function G.touch(key, unit, t)
	if key == nil then return nil end

	local existing = entries[key]
	if existing then
		-- A civilian can be re-registered after a logic transition; keep the memory
		-- and refresh only the unit reference, which may have been reacquired.
		if unit ~= nil then existing.unit = unit end
		return existing
	end

	local entry = { key = key, unit = unit, mem = M.new(t), idx = #order + 1 }
	entries[key] = entry
	order[entry.idx] = key
	count = count + 1
	return entry
end

-- Remove one civilian. Returns true if there was one to remove.
--
-- Swap-with-last keeps removal O(1). The swapped entry's index has to be rewritten
-- or the array and the map drift apart, which is the classic way this structure
-- silently loses or duplicates an element.
function G.forget(key)
	local entry = key ~= nil and entries[key] or nil
	if not entry then return false end

	local last = #order
	local idx = entry.idx
	if idx ~= last then
		local moved_key = order[last]
		order[idx] = moved_key
		local moved = entries[moved_key]
		if moved then moved.idx = idx end
	end
	order[last] = nil

	entries[key] = nil
	count = count - 1

	-- Release everything else keyed by this civilian. The persona cache and the
	-- generator's substream table are keyed the same way and are NOT self-cleaning:
	-- without this they retained one entry per unit ever seen for the whole heist,
	-- which is exactly the slow leak this module's amortised sweep exists to prevent.
	if CI.persona then CI.persona.forget(key) end
	if CI.rng then U.call(CI.rng, "forget", key) end

	-- Keep the cursor inside the array after it shrinks.
	if cursor > #order then cursor = 0 end
	return true
end

-- Inspect exactly ONE civilian and drop it if it is no longer worth holding.
-- Returns the key that was inspected, or nil when the registry is empty.
--
-- Two things make an entry disposable:
--   * the civilian has left the world -- died, was traded, or the level unloaded it;
--   * it has forgotten everything. Re-creating a record costs one table, so keeping
--     one for a civilian who has been calm for a minute buys nothing.
function G.sweep(t, half_life, is_alive)
	local n = #order
	if n == 0 then return nil end

	cursor = cursor % n + 1
	local key = order[cursor]
	local entry = entries[key]
	if not entry then return key end

	local gone = false
	if entry.unit ~= nil then
		if type(is_alive) == "function" then
			local ok, alive_now = U.try(is_alive, entry.unit)
			gone = ok and not alive_now
		end
	end

	if not gone and M.is_empty(entry.mem, t, half_life) then
		gone = true
	end

	if gone then G.forget(key) end
	return key
end

-- Every key currently held. Used by the selftest and the debug dump; the mod's own
-- decision path never iterates the registry.
function G.keys()
	local out = {}
	for i = 1, #order do out[i] = order[i] end
	return out
end
