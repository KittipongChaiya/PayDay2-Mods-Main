-- Auto Loot Bots :: budgeted line of sight (v5 situational awareness)
--
-- WHAT THIS IS NOT. The v5 requirements asked for "visibility analysis" and
-- "line-of-sight estimation" across the mission. A real visibility model -- every
-- point against every threat, maintained live -- is not affordable in PAYDAY 2's
-- single-threaded Lua at scan rate, and pretending otherwise would either drop
-- the frame rate or, worse, ship a number nobody had actually computed.
--
-- WHAT THIS IS. A small number of REAL raycasts per scan, cached and hard-capped,
-- answering only the specific questions a planner actually asks ("can this cover
-- point see that sniper?"). Three-valued on purpose:
--
--     true   -- cast, nothing in the way
--     false  -- cast, geometry blocks it
--     nil    -- UNKNOWN: no raycast API, out of budget, or the cast failed
--
-- The third value is the important one. A layer that returned "clear" when it had
-- run out of budget would be worse than having no visibility layer at all,
-- because a bot would walk into a sniper lane on the strength of a check that
-- never happened. Callers must handle nil; `clear(a, b, assume)` exists so a
-- caller has to write down which way it wants to be wrong.
--
-- COST CONTROL. Three mechanisms, all bounded:
--   * a per-scan cast budget (`los_budget`), refilled on tick;
--   * a TTL cache (`los_cache_ttl`) -- geometry is static, but doors, shutters and
--     units are not, so an answer has a short shelf life;
--   * a bounded cache (`los_cache_max`), evicted wholesale when full, so a long
--     heist cannot grow it forever.
-- Cache hits are free and do NOT consume budget: the budget caps *casts*, not
-- answers.
--
-- Read-only sensing: it inspects geometry and issues nothing, so it is on by
-- default.

local ALB = _G.AutoLootBots

ALB.visibility = ALB.visibility or (ALB.Manager and ALB.Manager.new("visibility"))
	or { name = "visibility", enabled = true }
local VIS = ALB.visibility

VIS._cache = VIS._cache or {}     -- key -> { v = true|false, t = cast time }
VIS._count = VIS._count or 0      -- live cache entries (kept, not recounted)
VIS._budget = VIS._budget or 0
VIS._now = VIS._now or 0
VIS._stats = VIS._stats or { casts = 0, hits = 0, refused = 0, blocked = 0 }

--============================================================================
-- capability
--============================================================================

-- Probed rather than assumed: World:raycast is the one engine call this module
-- makes, and a game build or mod set without it must degrade to "unknown" instead
-- of throwing on every query.
if ALB.capabilities and ALB.capabilities.register then
	ALB.capabilities:register("raycast", function()
		local w = rawget(_G, "World")
		return w ~= nil and type(w.raycast) == "function"
	end)
end

--============================================================================
-- pure helpers (headless-testable)
--============================================================================

-- A cache key for the unordered pair (a, b), bucketed so near-identical queries
-- share an answer. Visibility is mutual, so the two endpoint keys are ordered
-- lexicographically before joining -- casting a->b and b->a separately would be
-- pure waste. Sorting is on STRINGS built from numbers, never on engine values.
function VIS.cache_key(a, b, grid)
	grid = grid or 100
	local function bucket(p)
		return math.floor((p.x or 0) / grid) .. "_" ..
			math.floor((p.y or 0) / grid) .. "_" ..
			math.floor((p.z or 0) / grid)
	end
	local ka, kb = bucket(a), bucket(b)
	if ka <= kb then return ka .. "|" .. kb end
	return kb .. "|" .. ka
end

--============================================================================
-- the query
--============================================================================

function VIS:_enabled()
	if not (ALB.settings and ALB.settings.los_sampling) then return false end
	if ALB.capabilities and ALB.capabilities.supported then
		return ALB.capabilities:supported("raycast")
	end
	return false
end

-- Perform one real cast. Returns true (clear), false (blocked) or nil (the cast
-- itself failed). A raycast that returns a hit means something is in the way.
function VIS:_cast(a, b)
	local ok, hit = pcall(function()
		local w = rawget(_G, "World")
		local m = rawget(_G, "managers")
		local mask = 1
		if m and m.slot and m.slot.get_mask then
			local okm, got = pcall(function() return m.slot:get_mask("world_geometry") end)
			if okm and got ~= nil then mask = got end
		end
		return w:raycast("ray", a, b, "slot_mask", mask)
	end)
	if not ok then
		ALB.logger:debug(ALB.logger.SUB.intel, nil, "raycast failed: %s", tostring(hit))
		return nil
	end
	return hit == nil
end

-- Is there line of sight between `a` and `b`?
--   true / false -- an answer that was actually computed
--   nil          -- unknown; the caller must decide what to do about that
function VIS:los(a, b)
	if not a or not b then return nil end
	if not self:_enabled() then return nil end

	local key = VIS.cache_key(a, b, (ALB.C and ALB.C.los_cache_grid) or 100)
	local ttl = (ALB.C and ALB.C.los_cache_ttl) or 1.0
	local hit = self._cache[key]
	if hit and (self._now - hit.t) < ttl then
		self._stats.hits = self._stats.hits + 1
		return hit.v
	end

	if self._budget <= 0 then
		-- Out of budget. Deliberately NOT falling back to the stale cache entry or
		-- to an optimistic default: an expired answer is exactly as unknown as no
		-- answer, and saying otherwise is how a bot ends up in a sniper lane.
		self._stats.refused = self._stats.refused + 1
		return nil
	end
	self._budget = self._budget - 1
	self._stats.casts = self._stats.casts + 1

	local v = self:_cast(a, b)
	if v == nil then return nil end
	if v == false then self._stats.blocked = self._stats.blocked + 1 end
	self:_store(key, v)
	return v
end

-- Boolean line of sight, with the caller stating what an unknown answer should be
-- treated as. Written this way so the assumption is visible at the call site --
-- "assume blocked when we do not know" is a tactical decision, not a default.
function VIS:clear(a, b, assume_when_unknown)
	local v = self:los(a, b)
	if v == nil then return assume_when_unknown and true or false end
	return v
end

function VIS:_store(key, v)
	local max = (ALB.C and ALB.C.los_cache_max) or 256
	if self._count >= max and self._cache[key] == nil then
		-- Wholesale eviction rather than LRU bookkeeping: entries expire on a TTL
		-- anyway, so the cache is nearly worthless once it is this stale, and
		-- dropping it costs one table allocation instead of per-entry accounting.
		self._cache = {}
		self._count = 0
	end
	if self._cache[key] == nil then self._count = self._count + 1 end
	self._cache[key] = { v = v, t = self._now }
end

--============================================================================
-- manager lifecycle
--============================================================================

-- Refill the budget and advance the clock the TTL is measured against. This is
-- the only place the budget is replenished, which is what makes "per scan" mean
-- per scan rather than per query burst.
function VIS:tick(t)
	self._now = t or 0
	self._budget = (ALB.C and ALB.C.los_budget) or 8
end

function VIS:cache_size() return self._count end

-- Cumulative counters for the diagnostics dump. `refused` is the one to watch: a
-- rising count means the budget is too small for what the planner is asking, and
-- the planner is silently reasoning without visibility.
function VIS:stats()
	return { casts = self._stats.casts, hits = self._stats.hits,
		refused = self._stats.refused, blocked = self._stats.blocked,
		cached = self._count, budget = self._budget }
end

function VIS:_clear()
	self._cache = {}
	self._count = 0
	self._budget = 0
	self._now = 0
	self._stats = { casts = 0, hits = 0, refused = 0, blocked = 0 }
end

function VIS:on_start() self:_clear() end
function VIS:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(VIS)
end

return VIS
