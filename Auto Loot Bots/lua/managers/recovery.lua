-- Auto Loot Bots :: autonomous recovery (v5 execution)
--
-- The v4.1 watchdog is a good diagnostician and does nothing about what it finds.
-- It names a stuck bot, a leaked claim, a deadlocked job -- and then the player
-- still has to notice the log, understand it, and restart the heist. This closes
-- that loop for the failures that can be repaired safely from inside the mod.
--
-- WHAT IT REPAIRS, and why only these
--
--   STALE CLAIMS. A claim whose owner has stopped making progress locks a target
--   for everyone. The interaction driver refreshes its claim on every state
--   change, so a claim that has not moved in a long time genuinely is abandoned
--   -- and releasing it is exactly what a human would do. This is the one that
--   pays for the layer.
--
--   INDEX DISAGREEMENT. The blackboard keeps two mirrored indexes (resource ->
--   owner, owner -> resources). If they ever disagree, a resource is claimed by
--   somebody who does not know they hold it, and nothing will ever release it.
--   Rebuilding one side from the other is a total, local repair.
--
-- WHAT IT DOES NOT TOUCH, deliberately. It never cancels a loot job, never
-- re-issues an objective, never moves a bot. Those already have their own owners
-- (the job state machine, the navigation monitor, the interaction driver) with
-- their own bounds, and a second actor reaching into them would produce exactly
-- the kind of two-things-fighting bug this mod keeps having to diagnose. Recovery
-- releases RESERVATIONS and repairs INDEXES; the systems that own the work then
-- notice and re-plan on their own.
--
-- EVERY REPAIR IS RATE-LIMITED, COUNTED AND LOGGED. A recovery that fires
-- silently and often is indistinguishable from the bug it is hiding, so the
-- counters are part of the feature rather than debug dressing: if
-- `stale_claims_released` climbs steadily, something upstream is broken and this
-- layer is papering over it.

local ALB = _G.AutoLootBots

ALB.recovery = ALB.recovery or (ALB.Manager and ALB.Manager.new("recovery"))
	or { name = "recovery", enabled = true }
local RC = ALB.recovery

RC._counts = RC._counts or {}
RC._next = RC._next or 0

local function bump(name)
	RC._counts[name] = (RC._counts[name] or 0) + 1
end

--============================================================================
-- pure core
--============================================================================

-- Which of `stale` should actually be released this pass.
--
-- Bounded per sweep: releasing a dozen claims in one tick would hand a dozen
-- targets back at once and produce a stampede. Oldest first, because the oldest
-- is the most certainly abandoned. Sorting is on the numeric age -- never on the
-- owner or resource, which are engine userdata.
function RC.select_releases(stale, max_per_sweep)
	local sorted = {}
	for i = 1, #stale do sorted[i] = stale[i] end
	table.sort(sorted, function(a, b)
		if a.age == b.age then return tostring(a.resource) < tostring(b.resource) end
		return a.age > b.age
	end)
	local out = {}
	for i = 1, math.min(#sorted, max_per_sweep or 2) do out[i] = sorted[i] end
	return out
end

--============================================================================
-- repairs
--============================================================================

-- Release claims nobody is progressing.
--
-- Only claims carrying a timestamp are considered at all -- see
-- blackboard.stale_claims. A v4 claim with no metadata is never aged out, so this
-- cannot touch work whose owner simply never opted into being tracked.
function RC:_release_stale(now)
	local bb = ALB.blackboard
	if not (bb and bb.stale_claims) then return 0 end
	local ttl = (ALB.C and ALB.C.recovery_stale_ttl) or 45
	local ok, stale = pcall(function() return bb:stale_claims(now, ttl) end)
	if not ok or type(stale) ~= "table" or #stale == 0 then return 0 end

	local releases = RC.select_releases(stale, (ALB.C and ALB.C.recovery_max_per_sweep) or 2)
	for _, entry in ipairs(releases) do
		bb:release(entry.resource)
		bump("stale_claims_released")
		ALB.logger:warn(ALB.logger.SUB.watchdog, nil,
			"recovered: released %s, claimed by %s with no progress for %ds",
			tostring(entry.resource), tostring(entry.owner), math.floor(entry.age))
	end
	return #releases
end

-- Repair a disagreement between the blackboard's two claim indexes.
--
-- `_owner` (resource -> owner) is treated as the truth and `_owned` rebuilt from
-- it: the owner index is a convenience for lookups, while the owner map is what
-- every claim/release actually writes, so it is the one more likely to be right.
function RC:_repair_indexes()
	local bb = ALB.blackboard
	if not (bb and bb._owner and bb._owned) then return false end
	local broken = false
	for resource, owner in pairs(bb._owner) do
		local set = bb._owned[owner]
		if not set or not set[resource] then broken = true break end
	end
	if not broken then
		-- ...and the other direction: a resource listed under an owner who no
		-- longer holds it would keep that bot looking busy forever.
		for owner, set in pairs(bb._owned) do
			for resource in pairs(set) do
				if bb._owner[resource] ~= owner then broken = true break end
			end
			if broken then break end
		end
	end
	if not broken then return false end

	local rebuilt = {}
	for resource, owner in pairs(bb._owner) do
		local set = rebuilt[owner]
		if not set then
			set = {}
			rebuilt[owner] = set
		end
		set[resource] = true
	end
	bb._owned = rebuilt
	bump("claim_indexes_repaired")
	ALB.logger:warn(ALB.logger.SUB.watchdog, nil,
		"recovered: rebuilt the claim owner index after a disagreement")
	return true
end

--============================================================================
-- manager
--============================================================================

function RC:tick(t)
	if not (ALB.settings and ALB.settings.autonomous_recovery) then return end
	local now = t or 0
	if now < (self._next or 0) then return end
	self._next = now + ((ALB.C and ALB.C.recovery_interval) or 5)

	ALB.util.try(function() self:_repair_indexes() end, "recovery index repair")
	ALB.util.try(function() self:_release_stale(now) end, "recovery stale claims")
end

-- Repair counters, for the debug dump. A steadily climbing count means something
-- upstream is broken and this layer is masking it -- which is worth seeing.
function RC:counts()
	local out = {}
	for k, v in pairs(self._counts) do out[k] = v end
	return out
end

function RC:_clear()
	self._counts = {}
	self._next = 0
end

function RC:on_start() self:_clear() end
function RC:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(RC)
end

return RC
