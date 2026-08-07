-- Auto Loot Bots :: hierarchical task decomposition (v5 planning)
--
-- Behaviour trees (planning/bt.lua) answer "what should this bot do right now".
-- This module answers the other half: given the mission as it currently stands,
-- what does finishing it actually CONSIST of -- an ordered list of concrete steps
-- that the arbitration layer can then budget bots against.
--
-- Why hierarchical rather than a flat rule list: the interesting decisions are
-- conditional and nested. "Deal with the loot" means collect-then-deliver when an
-- escape is open, but collect-then-STAGE when it is not -- and staging is only
-- worth planning because it pays off later. Expressing that as flat rules means
-- every rule re-deriving the same conditions; expressing it as a decomposition
-- means each level states one decision.
--
-- THREE PROPERTIES WORTH THE NAME
--
--  1. AN UNKNOWN TASK IS PRIMITIVE. A task the domain does not define is emitted
--     as-is rather than raising. That is what lets a module contribute a step the
--     built-in domain has never heard of without registering anything, and it
--     means a typo degrades to "a step nobody claims" instead of a crash.
--
--  2. NO APPLICABLE METHOD IS NOT AN ERROR. It expands to nothing. "There is
--     nothing to do about securing the crew" is the correct, common answer when
--     nobody is down -- treating it as failure would make the normal case
--     exceptional.
--
--  3. DECOMPOSITION IS HARD-BOUNDED. Domains are data and data can be wrong; a
--     task that expands into itself must cost a truncated plan, never a hung
--     game. The bound is reported in the returned info rather than hidden, so a
--     truncated plan is visible in diagnostics instead of quietly short.
--
-- DOMAIN SHAPE
--   domain = {
--     [task_name] = { methods = {
--       { name = "...", when = fn(state, task) -> bool, subtasks = { ... } },
--       ...   -- tried in order; the first applicable one wins
--     } },
--   }
--   A subtask is a string, or a table { task = "name", ...parameters }.
--
-- Pure Lua: no engine access at all.

local ALB = _G.AutoLootBots

ALB.htn = ALB.htn or {}
local HTN = ALB.htn

-- Default expansion budget. Generous next to any real domain (the built-in
-- mission domain expands about six times) and small enough that a runaway one is
-- caught within a frame.
HTN.DEFAULT_MAX_STEPS = 64

--============================================================================
-- helpers
--============================================================================

-- Accept a subtask as either a bare name or a parameterised table, and always
-- hand back a table. Copied rather than referenced so a plan cannot be mutated
-- through the domain that produced it -- domains are shared, long-lived data.
local function as_task(entry)
	if type(entry) == "string" then return { task = entry } end
	if type(entry) == "table" and entry.task ~= nil then
		local copy = {}
		for k, v in pairs(entry) do copy[k] = v end
		return copy
	end
	return nil
end

-- Pick the first method whose condition holds. A method with no condition always
-- applies. A throwing condition is treated as not applicable, so one broken
-- predicate costs its own branch and the fallback method below it still gets a
-- turn -- the same failure posture as a behaviour-tree leaf.
local function choose_method(methods, state, task)
	for i = 1, #methods do
		local m = methods[i]
		if type(m) == "table" and type(m.subtasks) == "table" then
			if type(m.when) ~= "function" then
				return m
			end
			local ok, applies = pcall(m.when, state, task)
			if not ok then
				ALB.logger:debug(ALB.logger.SUB.behavior, nil,
					"htn method '%s' condition failed: %s",
					tostring(m.name or i), tostring(applies))
			elseif applies then
				return m
			end
		end
	end
	return nil
end

--============================================================================
-- decomposition
--============================================================================

-- Expand `goal` against `domain` in `state` into an ordered list of primitives.
--
-- Returns (steps, info) where info = { expansions, truncated }.
--
-- Implemented iteratively over an explicit work list rather than by recursion:
-- the bound then applies to total work rather than to stack depth, which is what
-- actually needs limiting when a domain fans out sideways.
function HTN.decompose(goal, state, domain, opts)
	opts = opts or {}
	local max_steps = opts.max_steps or HTN.DEFAULT_MAX_STEPS
	local steps, info = {}, { expansions = 0, truncated = false }

	local root = as_task(goal)
	if not root then return steps, info end
	domain = domain or {}
	state = state or {}

	-- Processed from the front, with expansions inserted at the front in order.
	-- That yields depth-first, left-to-right pre-order: the order a person reading
	-- the domain top to bottom would expect the plan to come out in.
	local pending = { root }

	while #pending > 0 do
		if info.expansions >= max_steps or #steps >= max_steps then
			info.truncated = true
			break
		end
		local task = table.remove(pending, 1)
		local entry = domain[task.task]
		local methods = entry and entry.methods

		if type(methods) ~= "table" then
			-- Primitive: nothing knows how to break this down, so it IS the step.
			steps[#steps + 1] = task
		else
			info.expansions = info.expansions + 1
			local method = choose_method(methods, state, task)
			if method then
				-- Insert this method's subtasks ahead of everything still queued,
				-- preserving their relative order.
				for i = #method.subtasks, 1, -1 do
					local sub = as_task(method.subtasks[i])
					if sub then table.insert(pending, 1, sub) end
				end
			end
			-- No applicable method: contributes nothing. See property 2.
		end
	end

	if info.truncated then
		ALB.logger:warn(ALB.logger.SUB.behavior, nil,
			"htn decomposition of '%s' hit the %d-step bound; the plan is truncated",
			tostring(root.task), max_steps)
	end
	return steps, info
end

--============================================================================
-- reading a plan
--============================================================================

-- A plan as one readable line, for logs and the diagnostics dump.
function HTN.names(steps)
	local out = {}
	for i, s in ipairs(steps or {}) do out[i] = tostring(s.task) end
	return table.concat(out, " > ")
end

function HTN.contains(steps, task_name)
	for _, s in ipairs(steps or {}) do
		if s.task == task_name then return true end
	end
	return false
end

-- The first step matching `task_name`, with its parameters, or nil.
function HTN.find(steps, task_name)
	for _, s in ipairs(steps or {}) do
		if s.task == task_name then return s end
	end
	return nil
end

return HTN
