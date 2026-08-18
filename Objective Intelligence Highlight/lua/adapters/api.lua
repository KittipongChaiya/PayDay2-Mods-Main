-- Objective Intelligence Highlight :: adapter extension point
--
-- An escape hatch, not a second detection system.
--
-- Objective detection is entirely generic: interaction state plus mission-script
-- analysis. If a heist defeats those rules, the mod's answer is to log the
-- unresolved case in debug mode -- not to guess. An adapter lets somebody who has
-- studied that specific heist supply the missing judgement, under strict limits:
--
--   * an adapter may DROP a candidate, or RE-CATEGORISE it;
--   * an adapter may NOT introduce a candidate the generic pass did not find;
--   * an adapter may NOT change `exposed`, so it cannot reveal a target the
--     mission has not legitimately made live. The visibility policy runs AFTER
--     adapters for exactly this reason;
--   * an adapter that raises, returns junk, or takes an opinion on something it
--     was not asked about is ignored.
--
-- With no adapter registered the whole layer is one `next()` check per pass.
--
-- See docs/ADAPTERS.md for the authoring guide.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log

OIH.adapters = OIH.adapters or {}
local Adapters = OIH.adapters

Adapters._registry = Adapters._registry or {}

local VALID_CATEGORY = {}
for _, category in ipairs(C.CATEGORY_ORDER) do VALID_CATEGORY[category] = true end

-- Register an adapter. `def.resolve(ctx)` is called once per evaluation pass and
-- may return a map of candidate key -> { drop = true } or { category = "..." }.
-- Returning nil means "no opinion", which is always valid and costs nothing.
--
-- Re-registering an id replaces the previous adapter, so a reload is idempotent.
function Adapters.register(id, def)
	if type(id) ~= "string" or id == "" then
		Log:warn("adapter registration rejected: id must be a non-empty string")
		return false
	end
	if type(def) ~= "table" or type(def.resolve) ~= "function" then
		Log:warn("adapter '%s' rejected: def.resolve must be a function", id)
		return false
	end

	Adapters._registry[id] = def
	Log:info("adapter '%s' registered", id)
	return true
end

function Adapters.unregister(id)
	if Adapters._registry[id] == nil then return false end
	Adapters._registry[id] = nil
	Log:info("adapter '%s' unregistered", id)
	return true
end

function Adapters.count()
	local n = 0
	for _ in pairs(Adapters._registry) do n = n + 1 end
	return n
end

function Adapters.ids()
	local out = {}
	for id in pairs(Adapters._registry) do out[#out + 1] = id end
	table.sort(out)
	return out
end

function Adapters.clear()
	Adapters._registry = {}
end

-- Apply every registered adapter to `candidates` (key -> candidate record).
--
-- Adapters run in sorted id order so the outcome does not depend on registration
-- order, and each one sees the result of the previous. Mutation is applied by
-- this module rather than by the adapter, which is what makes the limits above
-- enforceable rather than merely documented.
-- The verdicts one adapter has to say about the current candidate set, or nil.
local function collect_verdicts(id, adapter, ctx)
	local ok, verdicts = pcall(adapter.resolve, ctx)
	if not ok then
		Log:error("adapter '%s' raised and was ignored: %s", id, tostring(verdicts))
		return nil
	end
	if verdicts == nil then return nil end
	if type(verdicts) ~= "table" then
		Log:warn("adapter '%s' returned %s; expected a table or nil", id, type(verdicts))
		return nil
	end
	return verdicts
end

function Adapters.refine(candidates, ctx)
	if type(candidates) ~= "table" then return candidates end
	if next(Adapters._registry) == nil then return candidates end

	-- Refinement produces a NEW set rather than editing the caller's. Two reasons:
	-- the pass stays repeatable (adapter drops are otherwise destructive), and
	-- "an adapter may not introduce a candidate" becomes structural -- the output
	-- is built by copying entries that already existed, so an unknown key has
	-- nowhere to land.
	local current = {}
	for key, candidate in pairs(candidates) do current[key] = candidate end

	for _, id in ipairs(Adapters.ids()) do
		local verdicts = collect_verdicts(id, Adapters._registry[id], ctx)
		if verdicts then
			local next_set = {}
			for key, candidate in pairs(current) do next_set[key] = candidate end

			for key, verdict in pairs(verdicts) do
				local candidate = current[key]
				if not candidate then
					Log:debug("adapter '%s' referenced unknown candidate %s", id, tostring(key))
				elseif type(verdict) ~= "table" then
					Log:debug("adapter '%s' gave a malformed verdict for %s", id, tostring(key))
				elseif verdict.drop then
					next_set[key] = nil
				elseif verdict.category ~= nil then
					if VALID_CATEGORY[verdict.category] then
						-- A revised copy, so the candidate the caller built is left
						-- exactly as the generic pass produced it.
						local revised = {}
						for field, value in pairs(candidate) do revised[field] = value end
						revised.category = verdict.category
						revised.refined_by = id
						next_set[key] = revised
					else
						Log:warn("adapter '%s' proposed unknown category '%s'", id, tostring(verdict.category))
					end
				end
			end

			current = next_set
		end
	end

	return current
end

return Adapters
