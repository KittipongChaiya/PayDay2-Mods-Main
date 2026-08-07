-- Auto Loot Bots :: event bus (v3 core)
--
-- A tiny, dependency-free publish/subscribe hub. The v3 goal is to be
-- event-driven instead of poll-driven: vanilla game hooks (core/hooks.lua) and
-- internal subsystems publish named events here, and managers subscribe to the
-- ones they care about, so heavy replanning runs on change rather than every
-- frame.
--
-- Two delivery modes:
--   emit(name, data)   deliver synchronously, right now (internal signalling).
--   queue(name, data)  enqueue for the next pump(); used by game hooks that fire
--                      mid-frame, so handlers run at a safe point in the
--                      controller update rather than re-entrantly inside engine
--                      code we are hooked into.
--
-- Every handler call is guarded, so one bad subscriber can never break event
-- delivery to the others or the frame. Pure Lua: it loads and runs under the
-- headless test harness with no engine present.

local ALB = _G.AutoLootBots

ALB.events = ALB.events or {}
local E = ALB.events

-- event_name -> { list = { {key=, fn=}, ... }, index = { key -> position } }
E._subs = E._subs or {}
-- pending { name=, data= } awaiting the next pump()
E._queue = E._queue or {}

-- A subscriber that throws is a real defect: the bus keeps running, so the failure
-- is invisible unless it is reported. v4.1 raises it to WARN under the `events`
-- subsystem so a broken handler surfaces at the default log level rather than
-- only when someone thinks to turn on DEBUG.
local function warn_log(msg)
	local L = ALB.logger
	if L and L.warn then
		L:warn(L.SUB.events, nil, "%s", msg)
	elseif ALB.log and ALB.log.c then
		ALB.log:c("events", msg)
	end
end

-- Subscribe fn to `name` under `key`. Re-subscribing the same key replaces the
-- handler (idempotent, mirroring BLT's keyed Hooks:Add), so modules can register
-- freely on reload without stacking duplicates.
function E:subscribe(name, key, fn)
	if type(name) ~= "string" or name == "" then return false end
	if key == nil then return false end
	if type(fn) ~= "function" then return false end
	local bucket = self._subs[name]
	if not bucket then
		bucket = { list = {}, index = {} }
		self._subs[name] = bucket
	end
	local pos = bucket.index[key]
	if pos then
		bucket.list[pos].fn = fn
	else
		bucket.list[#bucket.list + 1] = { key = key, fn = fn }
		bucket.index[key] = #bucket.list
	end
	return true
end

function E:unsubscribe(name, key)
	local bucket = self._subs[name]
	if not bucket then return false end
	local pos = bucket.index[key]
	if not pos then return false end
	table.remove(bucket.list, pos)
	bucket.index[key] = nil
	-- Re-index the entries that shifted down.
	for i = pos, #bucket.list do
		bucket.index[bucket.list[i].key] = i
	end
	return true
end

function E:has_subscribers(name)
	local bucket = self._subs[name]
	return (bucket and #bucket.list > 0) and true or false
end

-- Deliver `name` to every current subscriber, right now. Returns how many
-- handlers ran without error. Iterates a snapshot so a handler may safely
-- (un)subscribe during delivery.
function E:emit(name, data)
	local bucket = self._subs[name]
	if not bucket or #bucket.list == 0 then return 0 end
	local snap = {}
	for i = 1, #bucket.list do snap[i] = bucket.list[i] end
	local ran = 0
	for i = 1, #snap do
		local entry = snap[i]
		local ok, err = pcall(entry.fn, data, name)
		if ok then
			ran = ran + 1
		else
			warn_log("handler '" .. tostring(entry.key) .. "' for '" .. name .. "' failed: " .. tostring(err))
		end
	end
	return ran
end

-- Enqueue an event for the next pump(). Safe to call from inside a game hook.
function E:queue(name, data)
	if type(name) ~= "string" or name == "" then return false end
	self._queue[#self._queue + 1] = { name = name, data = data }
	return true
end

-- Drain the queue, delivering each event via emit(). Handlers that queue further
-- events have them delivered on the *next* pump (we swap the queue out first), so
-- a pump always terminates. Returns the number of handler invocations.
function E:pump()
	if #self._queue == 0 then return 0 end
	local drained = self._queue
	self._queue = {}
	local ran = 0
	for i = 1, #drained do
		ran = ran + self:emit(drained[i].name, drained[i].data)
	end
	return ran
end

function E:queued_count()
	return #self._queue
end

-- Drop pending (undelivered) events without touching subscriptions. Called on
-- heist teardown so stale events don't leak into the next session.
function E:clear_queue()
	self._queue = {}
end

-- Full reset: drop all subscriptions and pending events. Used by tests.
function E:clear_all()
	self._subs = {}
	self._queue = {}
end
