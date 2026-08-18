-- Objective Intelligence Highlight :: failure containment
--
-- Every entry point this mod exposes to the engine runs inside a hook the game
-- installed, so an uncaught error surfaces as a crash in unrelated base-game
-- code. Nothing here is clever; it is the single place that decides what happens
-- when something goes wrong, so the rest of the mod can be written as if
-- failures do not exist.
--
-- Two rules the rest of the codebase relies on:
--   * a guarded call NEVER propagates an error to its caller;
--   * a guarded call reports at most one error per call site per session, so a
--     fault inside a per-frame path cannot turn into a log flood.

local OIH = _G.ObjectiveIntel
local Log = OIH.log

OIH.guard = OIH.guard or {}
local G = OIH.guard

-- Call sites that have already reported, keyed by the label passed in.
G._reported = G._reported or {}

function G.reset_reports()
	G._reported = {}
end

-- Run fn(...) with errors contained. Returns ok, result -- callers that care
-- check `ok`, callers that do not can ignore both.
function G.call(label, fn, ...)
	if type(fn) ~= "function" then return false, nil end
	local ok, result = pcall(fn, ...)
	if not ok then
		if not G._reported[label] then
			G._reported[label] = true
			Log:error("%s failed (further reports from this site suppressed): %s", label, tostring(result))
		end
		return false, nil
	end
	return true, result
end

-- Wrap fn so it can be handed straight to the engine as a callback. The returned
-- function swallows errors and returns nothing, which is what every hook this
-- mod installs wants.
function G.wrap(label, fn)
	return function(...)
		G.call(label, fn, ...)
	end
end

-- alive() is a game global; headless it comes from the test harness. Treating a
-- missing global as "not alive" is the safe direction -- the mod skips the unit
-- rather than calling methods on something that may be destroyed.
function G.is_alive(unit)
	if unit == nil then return false end
	local alive_fn = rawget(_G, "alive")
	if type(alive_fn) ~= "function" then return false end
	local ok, result = pcall(alive_fn, unit)
	return ok and result and true or false
end

-- Fetch an extension off a unit without assuming it exists. Units in PAYDAY 2
-- carry wildly different extension sets, and calling a missing one raises.
function G.ext(unit, name)
	if not G.is_alive(unit) then return nil end
	local accessor = unit[name]
	if type(accessor) ~= "function" then return nil end
	local ok, ext = pcall(accessor, unit)
	if not ok then return nil end
	return ext
end

-- Call a method on an object when both object and method exist. Returns
-- ok, result. Used for the handful of engine calls whose availability varies
-- between game builds and between host and client.
function G.invoke(object, method, ...)
	if type(object) ~= "table" and type(object) ~= "userdata" then return false, nil end
	local fn = object[method]
	if type(fn) ~= "function" then return false, nil end
	local ok, result = pcall(fn, object, ...)
	if not ok then return false, nil end
	return true, result
end

-- A manager off the global `managers` table, or nil when the game has not built
-- it yet (menu state, early boot, headless tests).
function G.manager(name)
	local managers = rawget(_G, "managers")
	if type(managers) ~= "table" then return nil end
	return managers[name]
end

return G
