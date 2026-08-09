-- Enhanced Team AI (loud) :: event bus
--
-- The only thing this exists for is decoupling the gate from its consumers: the
-- gate announces "loud opened" and does not need to know that the patch layer,
-- the controller and the interop shim all care.
--
-- Delivery order is by subscriber key, not by hash order. That is not tidiness:
-- two subscribers that both react to the same transition must run in the same
-- order every time, or the mod stops being reproducible.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL and ETAL.util
local L = ETAL and ETAL.log

local E = { _subs = {} }

function E:subscribe(event, key, fn)
	if type(fn) ~= "function" then return false end
	local bucket = self._subs[event]
	if not bucket then
		bucket = {}
		self._subs[event] = bucket
	end
	bucket[key] = fn
	return true
end

function E:unsubscribe(event, key)
	local bucket = self._subs[event]
	if bucket then bucket[key] = nil end
end

function E:publish(event, ...)
	local bucket = self._subs[event]
	if not bucket then return 0 end

	local keys = U.sorted_keys(bucket)
	local delivered = 0
	for _, key in ipairs(keys) do
		local fn = bucket[key]
		if fn then
			-- A listener that raises must not take the publisher, or its
			-- siblings, down with it.
			local ok = U.try("events." .. tostring(event) .. "." .. tostring(key), fn, ...)
			if ok then delivered = delivered + 1 end
		end
	end
	return delivered
end


function E:clear()
	self._subs = {}
end

if ETAL then ETAL.events = E end
if L then L:trace(L.SUB.boot, "event bus ready") end

return E
