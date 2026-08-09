-- Enhanced Team AI (loud) :: shared primitives
--
-- The bottom of the dependency DAG: everything may depend on this, and this
-- depends on nothing but the Lua standard library and the engine's alive().
--
-- Two of these exist because of specific ways the Diesel engine bites:
--
--   sorted_keys  unit:key() is userdata. It has no `<`, so table.sort over raw
--                keys raises. Iteration order of a hash table is also not stable
--                in LuaJIT, which would make every decision non-reproducible.
--                Sorting a tostring() projection fixes both at once.
--
--   try          a mod error inside an engine callback can take the heist down.
--                Every engine-facing call goes through here, and a context that
--                keeps failing is reported once and then counted in silence --
--                the failure mode to avoid is a per-frame error spamming the
--                console until the player force-quits.

local ETAL = _G.EnhancedTeamAILoud
local U = {}

local ERROR_LOG_ONCE_PER_CONTEXT = true

U._errors = {}
U._reported = {}

--- Numeric ------------------------------------------------------------------

function U.clamp(v, lo, hi)
	if type(v) ~= "number" then return lo end
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end


function U.lerp(a, b, f)
	return a + (b - a) * U.clamp(f, 0, 1)
end

--- Tables -------------------------------------------------------------------

-- Deterministic key order for a table keyed by engine units.
--
-- Returns the RAW keys (so they stay usable for lookup), ordered by their
-- tostring() projection. Never compares the keys themselves.
function U.sorted_keys(t)
	local projections, by_projection = {}, {}
	for k in pairs(t) do
		local p = tostring(k)
		-- Two distinct keys can in principle project to the same string; keep a
		-- list per projection so neither is silently dropped.
		local bucket = by_projection[p]
		if bucket then
			bucket[#bucket + 1] = k
		else
			by_projection[p] = { k }
			projections[#projections + 1] = p
		end
	end
	table.sort(projections)
	local out, n = {}, 0
	for _, p in ipairs(projections) do
		for _, k in ipairs(by_projection[p]) do
			n = n + 1
			out[n] = k
		end
	end
	return out
end

function U.count(t)
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

--- Engine safety ------------------------------------------------------------

-- alive() raises in-engine when handed something that is not a unit. This is
-- the only place the mod calls it, and it answers "no" rather than raising.
function U.alive_unit(u)
	if type(u) ~= "table" and type(u) ~= "userdata" then return false end
	local ok, result = pcall(_G.alive, u)
	return ok and result and true or false
end

--- Error containment --------------------------------------------------------

function U.error_count(context)
	return U._errors[context] or 0
end

function U.reset_errors(context)
	if context then
		U._errors[context] = nil
		U._reported[context] = nil
	else
		U._errors, U._reported = {}, {}
	end
end

-- Count a failure and log it once per context. Never raises.
--
-- This exists so that nothing in the mod ever has to call error() to get a
-- failure recorded. Raising as a way of reporting is not a style question here:
-- SuperBLT treats a raise during its hook-file load phase as fatal even when a
-- pcall has already caught it, so an error() used to signal "not ready yet"
-- takes the game down on the loading screen.
function U.report(context, message)
	U._errors[context] = (U._errors[context] or 0) + 1

	if ERROR_LOG_ONCE_PER_CONTEXT and U._reported[context] then return end
	U._reported[context] = true

	local logger = ETAL and ETAL.log
	if logger and logger.error then
		logger:error(context, "%s", tostring(message))
	elseif _G.log then
		_G.log("[Enhanced Team AI (loud)] error in " .. tostring(context) .. ": " .. tostring(message))
	end
end

-- Call fn(...) with every error contained. Returns ok, value-or-error.
function U.try(context, fn, ...)
	local ok, result = pcall(fn, ...)
	if ok then return true, result end
	U.report(context, result)
	return false, result
end

if ETAL then ETAL.util = U end

return U
