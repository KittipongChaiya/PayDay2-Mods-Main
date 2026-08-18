-- Objective Intelligence Highlight :: event bus
--
-- Engine hooks fire deep inside base-game code -- inside ObjectInteractionManager
-- while it is iterating its own unit list, inside a mission element mid-execution.
-- Running mod logic there risks mutating a container the caller is walking, and
-- any error lands in the game's stack rather than ours.
--
-- So hooks do exactly one thing: queue an event and return. The controller drains
-- the queue once per frame, outside any engine call. That makes the mod's reaction
-- ordering deterministic and keeps the cost inside a hook to a table insert.
--
-- The bus deliberately does NOT coalesce by itself: several distinct events can
-- collapse into a single recompute, and deciding that is the controller's job.

local OIH = _G.ObjectiveIntel
local Log = OIH.log

OIH.events = OIH.events or {}
local E = OIH.events

E.QUEUE_LIMIT = 512

E._queue = E._queue or {}
E._subs = E._subs or {}
E._dropped = E._dropped or 0

-- Subscribe `fn` to `name` under `id`. Re-registering the same id replaces the
-- previous callback, which makes subscription idempotent across a reload.
function E:on(name, id, fn)
	self._subs[name] = self._subs[name] or {}
	self._subs[name][id] = fn
end

function E:off(name, id)
	if self._subs[name] then self._subs[name][id] = nil end
end

-- Enqueue an event. Safe to call from inside any engine callback.
--
-- The queue is bounded: if the drain ever stops running (a controller fault, a
-- level teardown mid-frame) an unbounded queue would grow until the process ran
-- out of memory. Dropping the newest event and counting it is the survivable
-- failure -- highlights go stale, the game does not.
function E:queue(name, data)
	if #self._queue >= self.QUEUE_LIMIT then
		self._dropped = self._dropped + 1
		-- Overflow means the drain stopped running, and a dropped membership event
		-- is not recoverable -- so it is reported once rather than left for the
		-- diagnostic report nobody thinks to run.
		if self._dropped == 1 then
			Log:warn("event queue full (%d); highlights may go stale until the next heist",
				self.QUEUE_LIMIT)
		end
		return false
	end
	self._queue[#self._queue + 1] = { name = name, data = data }
	return true
end

function E:pending()
	return #self._queue
end

function E:dropped()
	return self._dropped
end

-- Dispatch everything queued so far and return how many events were handled.
--
-- The queue is swapped out before dispatch, so a handler that queues more work
-- (legitimately -- an objective change that triggers a re-scan) is processed on
-- the NEXT drain rather than extending this one into an unbounded loop.
function E:drain()
	local batch = self._queue
	if #batch == 0 then return 0 end
	self._queue = {}

	for _, event in ipairs(batch) do
		local subs = self._subs[event.name]
		if subs then
			for id, fn in pairs(subs) do
				local ok, err = pcall(fn, event.data, event.name)
				if not ok then
					Log:error("handler '%s' for event '%s' failed: %s",
						tostring(id), tostring(event.name), tostring(err))
				end
			end
		end
	end

	return #batch
end

-- Drop everything pending. Used on level teardown so events raised by units being
-- destroyed cannot be delivered against the next heist's state.
function E:clear()
	self._queue = {}
	self._dropped = 0
end

return E
