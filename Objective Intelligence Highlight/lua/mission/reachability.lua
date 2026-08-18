-- Objective Intelligence Highlight :: significance analysis
--
-- Answers one question about a mission element: "if the player triggers this,
-- does anything mission-relevant happen?"
--
-- It answers it by walking the execution graph outward and recording which
-- *kinds* of significant element it lands on -- an objective, the end of the
-- heist, a piece of equipment, a loot secure. That is what separates the fuse box
-- that advances the heist from the ATM that does not, without knowing a single
-- heist or unit name.
--
-- Two properties matter as much as the answer itself:
--
--   * Traversal only passes through ENABLED elements. A disabled element is one
--     the mission has not exposed yet, so a chain that reaches an objective only
--     through a disabled toggle is correctly reported as not-yet-significant.
--     This is the mechanism that keeps future objectives dark.
--
--   * The walk is bounded in depth and in total visits. A mission script is
--     hostile input as far as this module is concerned: cycles are normal and
--     some scripts are very wide. Hitting a bound marks the result `truncated`
--     rather than failing.
--
-- Results are memoised per graph generation, so the walk runs once per element
-- per heist (and again only when element enabled state actually changes).

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Log = OIH.log
local Graph = OIH.graph

OIH.reachability = OIH.reachability or {}
local R = OIH.reachability

local MAX_DEPTH = C.TUNING.max_walk_depth
local MAX_VISITS = C.TUNING.max_walk_visits

R._cache = { [true] = {}, [false] = {} }
R._cache_generation = -1
R._walks = 0

local function ensure_cache()
	local generation = Graph:generation()
	if R._cache_generation ~= generation then
		R._cache = { [true] = {}, [false] = {} }
		R._cache_generation = generation
	end
end

--============================================================================
-- the walk
--============================================================================

local EMPTY = {
	significant = false,
	kinds = {},
	objectives = {},
	truncated = false,
	visits = 0,
}

-- Breadth-first from `root`'s successors. The root itself is never counted --
-- the question is what triggering it *causes*, and an ElementInteraction is
-- never significant on its own.
--
-- BFS with an explicit visited set (rather than memoised recursion) is
-- deliberate: mission graphs contain cycles, and a per-node memo of "everything
-- reachable from here" is ill-defined in the presence of one. Caching only the
-- root's answer is well-defined and, since roots are just the interaction
-- elements, cheap enough to compute once per heist.
local function walk(root, require_enabled)
	local kinds, objectives = {}, {}
	local visited = { [root] = true }
	local frontier = { root }
	local depth, visits, truncated = 0, 0, false
	local significant = false

	while #frontier > 0 do
		if depth >= MAX_DEPTH then
			truncated = true
			break
		end
		depth = depth + 1

		local next_frontier = {}

		-- The two edge kinds carry different amounts of information, and are treated
		-- accordingly.
		--
		-- An EXECUTES edge (`on_executed`) actually runs the target, so it is gated
		-- on the target being enabled and the walk continues through it.
		--
		-- An ENABLES edge (a toggle's targets) only makes the target ELIGIBLE --
		-- ElementToggle sets `_values.enabled` and nothing else
		-- (coreelementtoggle.lua:24-32); something must still execute the element
		-- afterwards. So the target is not gated on its enabled state (being
		-- disabled is the whole point), it counts for its own significance, and the
		-- walk STOPS there. Continuing would claim that everything downstream of a
		-- merely-enabled element is a consequence of this interaction, which is not
		-- something the script says.
		local function consider(target, gated, terminal)
			if visited[target] then return true end
			visited[target] = true

			visits = visits + 1
			if visits > MAX_VISITS then
				truncated = true
				return false
			end

			local node = Graph:node(target)
			-- An unknown id is a dangling edge (an element removed by a mission
			-- filter, or a cross-continent reference that was not loaded). Skipping
			-- it is correct and common.
			if not node then return true end
			if gated and not node.values.enabled then return true end

			local kind = C.SIGNIFICANT[node.class]
			if kind then
				significant = true
				kinds[kind] = true
				if kind == "objective" then
					local objective_id = node.values.objective
					if objective_id and objective_id ~= "none" then
						objectives[objective_id] = node.values.state or "activate"
					end
				end
			end

			if not terminal then
				next_frontier[#next_frontier + 1] = target
			end
			return true
		end

		for _, id in ipairs(frontier) do
			for _, successor in ipairs(Graph:successors(id)) do
				if not consider(successor, require_enabled, false) then break end
			end
			if not truncated then
				for _, target in ipairs(Graph:enables(id)) do
					if not consider(target, false, true) then break end
				end
			end
			if truncated then break end
		end

		if truncated then break end
		frontier = next_frontier
	end

	return {
		significant = significant,
		kinds = kinds,
		objectives = objectives,
		truncated = truncated,
		visits = visits,
	}
end

--============================================================================
-- public
--============================================================================

-- Analyse `id`. `require_enabled` defaults to true; pass false to see what the
-- chain would reach if every gate were open (used by the spoiler setting and by
-- the debug report, never by the default presentation path).
function R:analyse(id, require_enabled)
	if id == nil or not Graph:is_built() then return EMPTY end
	if require_enabled == nil then require_enabled = true end

	ensure_cache()

	local cache = self._cache[require_enabled and true or false]
	local hit = cache[id]
	if hit then return hit end

	if not Graph:node(id) then
		cache[id] = EMPTY
		return EMPTY
	end

	local result = walk(id, require_enabled)
	self._walks = self._walks + 1
	cache[id] = result

	if result.truncated then
		Log:debug("reachability walk from element %s hit a bound after %d visits",
			tostring(id), result.visits)
	end

	return result
end

-- Merge the analyses of several elements. A world unit can be watched by more
-- than one sequence trigger, and what interacting with it achieves is the union
-- of what those triggers lead to -- picking one arbitrarily would be a guess.
--
-- Each id is still analysed (and memoised) individually; only the merge is done
-- here, so the cost is one cheap pass over an already-computed result.
function R:analyse_many(ids, require_enabled)
	if type(ids) ~= "table" or #ids == 0 then return EMPTY end
	if #ids == 1 then return self:analyse(ids[1], require_enabled) end

	local kinds, objectives = {}, {}
	local significant, truncated, visits = false, false, 0

	for _, id in ipairs(ids) do
		local result = self:analyse(id, require_enabled)
		significant = significant or result.significant
		truncated = truncated or result.truncated
		visits = visits + result.visits
		for kind in pairs(result.kinds) do kinds[kind] = true end
		for objective_id, state in pairs(result.objectives) do
			objectives[objective_id] = objectives[objective_id] or state
		end
	end

	return {
		significant = significant,
		kinds = kinds,
		objectives = objectives,
		truncated = truncated,
		visits = visits,
	}
end

-- Convenience predicate for the common case.
function R:is_significant(id)
	return self:analyse(id).significant
end

function R:clear_cache()
	self._cache = { [true] = {}, [false] = {} }
	self._cache_generation = -1
	self._walks = 0
end

function R:stats()
	local cached = 0
	for _, by_id in pairs(self._cache) do
		for _ in pairs(by_id) do cached = cached + 1 end
	end
	return { walks = self._walks, cached = cached, generation = self._cache_generation }
end

return R
