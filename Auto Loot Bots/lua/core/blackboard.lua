-- Auto Loot Bots :: shared coordination blackboard (v4 core)
--
-- A tiny, dependency-free shared store the v4 mission coordinator and behaviour
-- modules use to cooperate: arbitrary world *facts* (danger level, escape state,
-- ECM coverage windows, ...) plus *claims* -- a generalisation of the v2/v3 bag
-- reservation index (jobs.lua ALB.assignment) to any resource key (a drill, an
-- ECM slot, an interaction, a mission item), so no two bots pursue the same
-- target and execution can be synchronised through one authority.
--
-- Claims are strictly 1 resource -> 1 owner, but an owner may hold many
-- resources (unlike a loot job, which is one bag per bot). A bidirectional index
-- keeps owner_of() and claims_by() both O(1)/O(k) and always consistent, which
-- the in-game self-test asserts.
--
-- Pure Lua: it loads and runs under the headless test harness with no engine.

local ALB = _G.AutoLootBots

ALB.blackboard = ALB.blackboard or {}
local BB = ALB.blackboard

BB._facts = BB._facts or {}     -- key -> value
BB._owner = BB._owner or {}     -- resource_key -> owner_key
BB._owned = BB._owned or {}     -- owner_key -> { resource_key = true, ... }
-- v5: optional per-claim metadata { intent, eta, since, touched }. A third index
-- rather than fields on the claim, so v4's two-argument claim() is untouched and
-- a claim carrying no metadata costs no allocation at all.
BB._meta = BB._meta or {}       -- resource_key -> { ... }

--== facts ==================================================================
function BB:set(key, value) self._facts[key] = value end
function BB:get(key) return self._facts[key] end
function BB:clear(key) self._facts[key] = nil end

--== claims (generalised reservation) =======================================

-- Claim `resource_key` for `owner_key`. Granted (returns true) when the resource
-- is free or already owned by the same owner (idempotent); refused (false) when a
-- different owner holds it.
-- `meta` (v5, optional) records why the claim was made and when, so the teamwork
-- layer can tell a long job from a stuck one. Supplying it on a re-claim by the
-- same owner refreshes it; a REFUSED claim never touches the holder's metadata.
function BB:claim(resource_key, owner_key, meta)
	local cur = self._owner[resource_key]
	if cur ~= nil then
		if cur ~= owner_key then return false end
		if meta ~= nil then self._meta[resource_key] = meta end
		return true
	end
	self._owner[resource_key] = owner_key
	local set = self._owned[owner_key]
	if not set then
		set = {}
		self._owned[owner_key] = set
	end
	set[resource_key] = true
	if meta ~= nil then self._meta[resource_key] = meta end
	return true
end

function BB:release(resource_key)
	local owner = self._owner[resource_key]
	if owner == nil then return end
	self._owner[resource_key] = nil
	self._meta[resource_key] = nil
	local set = self._owned[owner]
	if set then
		set[resource_key] = nil
		if next(set) == nil then self._owned[owner] = nil end
	end
end

function BB:is_claimed(resource_key) return self._owner[resource_key] ~= nil end
function BB:owner_of(resource_key) return self._owner[resource_key] end

-- Every resource an owner currently holds, as a fresh list (safe to sort/iterate).
function BB:claims_by(owner_key)
	local out = {}
	local set = self._owned[owner_key]
	if set then
		for resource_key in pairs(set) do out[#out + 1] = resource_key end
	end
	return out
end

-- How many resources an owner holds. Same answer as #claims_by, without building
-- the list -- the overload check runs over every bot every scan.
function BB:count_by(owner_key)
	local set = self._owned[owner_key]
	if not set then return 0 end
	local n = 0
	for _ in pairs(set) do n = n + 1 end
	return n
end

-- Drop every claim an owner held -- used when a bot goes down, is recalled, or
-- leaves, so its targets return to the pool for reassignment.
function BB:release_all_by(owner_key)
	local set = self._owned[owner_key]
	if not set then return end
	for resource_key in pairs(set) do
		self._owner[resource_key] = nil
		self._meta[resource_key] = nil
	end
	self._owned[owner_key] = nil
end

--== v5: metadata, ageing and orphans ========================================

function BB:meta_of(resource_key) return self._meta[resource_key] end

-- Record that progress was made on a claim. Resets its age, so a long job is not
-- mistaken for a stuck one.
function BB:touch(resource_key, now)
	local meta = self._meta[resource_key]
	if meta then meta.touched = now end
end

-- Claims that have gone `ttl` seconds without progress, as
-- { { resource, owner, age }, ... }. Unordered: callers sort by the numeric age
-- if they need to, never by the owner (which is engine userdata).
--
-- A claim carrying no timestamp is NEVER reported stale. Every v4 call site
-- passes no metadata, and ageing those from an assumed zero would declare the
-- whole existing system stale on the first check.
function BB:stale_claims(now, ttl)
	local out = {}
	for resource_key, owner in pairs(self._owner) do
		local meta = self._meta[resource_key]
		local last = meta and (meta.touched or meta.since)
		if last ~= nil then
			local age = (now or 0) - last
			if age > (ttl or 0) then
				out[#out + 1] = { resource = resource_key, owner = owner, age = age }
			end
		end
	end
	return out
end

-- Claims whose owner is not in `live` (a set of owner keys), as
-- { { resource, owner }, ... }.
--
-- Refuses to answer for an empty or absent live set, returning nothing. That is
-- the dangerous case: if the roster could not be read, EVERY claim looks
-- orphaned, and a caller acting on that would release the entire crew's work in
-- one go. Declining to answer is the only safe response to not knowing.
function BB:orphan_claims(live)
	local out = {}
	if type(live) ~= "table" or next(live) == nil then return out end
	for resource_key, owner in pairs(self._owner) do
		if not live[owner] then
			out[#out + 1] = { resource = resource_key, owner = owner }
		end
	end
	return out
end

-- Full reset: drop all facts and claims. Called on heist start/stop so nothing
-- leaks between sessions.
function BB:reset()
	self._facts = {}
	self._owner = {}
	self._owned = {}
	self._meta = {}
end
