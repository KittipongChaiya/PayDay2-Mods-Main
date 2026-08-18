-- Objective Intelligence Highlight :: objective state mirror
--
-- Holds which objectives the game currently considers active and which it has
-- completed. That is the difference between "this interaction advances the heist"
-- (secondary) and "this interaction is the thing the HUD is telling you to do
-- right now" (primary).
--
-- The mirror is refreshed by snapshot, never by replaying individual transitions.
-- Objective hooks fire *after* ObjectivesManager has updated its own tables, so
-- reading `get_active_objectives()` / `get_completed_objectives()` at that moment
-- is both authoritative and immune to the cases a replay would get wrong -- an
-- objective with an `amount` completes several times before it leaves the active
-- set, and `complete_and_activate_objective` closes out every active objective
-- before opening the new one.
--
-- It works identically on a client: ElementObjective:client_on_executed runs
-- there too, so a client's ObjectivesManager tracks the same objectives.
--
-- The module itself is pure: it never reads a manager, it is handed the data.

local OIH = _G.ObjectiveIntel

OIH.mission_state = OIH.mission_state or {}
local State = OIH.mission_state

State._active = State._active or {}
State._completed = State._completed or {}
State._revision = State._revision or 0

function State:reset()
	self._active = {}
	self._completed = {}
	self._revision = self._revision + 1
end

-- Bumped whenever the mirror changes. Callers that cache a category decision key
-- it on this so a change to the active objective re-colours everything.
function State:revision()
	return self._revision
end

function State:is_active(id)
	return id ~= nil and self._active[id] == true
end

function State:is_completed(id)
	return id ~= nil and self._completed[id] == true
end

function State:has_active()
	return next(self._active) ~= nil
end

-- Deterministic order, for diagnostics and tests. Objective ids are strings, so
-- a plain sort is well-defined.
function State:active_ids()
	local out = {}
	for id in pairs(self._active) do out[#out + 1] = id end
	table.sort(out)
	return out
end

function State:completed_ids()
	local out = {}
	for id in pairs(self._completed) do out[#out + 1] = id end
	table.sort(out)
	return out
end

local function same_keys(a, b)
	for k in pairs(a) do if not b[k] then return false end end
	for k in pairs(b) do if not a[k] then return false end end
	return true
end

-- Replace the mirror with an authoritative snapshot. `active` and `completed` are
-- keyed by objective id (the shape ObjectivesManager stores them in, so the
-- caller can pass them straight through). Returns true when anything changed.
function State:snapshot(active, completed)
	local new_active, new_completed = {}, {}
	if type(active) == "table" then
		for id in pairs(active) do new_active[id] = true end
	end
	if type(completed) == "table" then
		for id in pairs(completed) do new_completed[id] = true end
	end

	if same_keys(new_active, self._active) and same_keys(new_completed, self._completed) then
		return false
	end

	self._active = new_active
	self._completed = new_completed
	self._revision = self._revision + 1
	return true
end

return State
