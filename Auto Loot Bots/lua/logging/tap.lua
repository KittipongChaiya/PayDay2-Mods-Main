-- Auto Loot Bots :: automatic instrumentation taps
--
-- The mod already funnels almost everything through a handful of chokepoints:
--
--   ALB.events    every state change worth reacting to is published here
--   ALB.registry  every manager's lifecycle call goes through one guarded call
--   ALB.tasks     every coordinator task instance starts and ends here
--
-- Wrapping those is worth more than a hundred hand-placed log calls, and it cannot
-- drift out of date: a new manager, event or task type is instrumented the moment
-- it exists. (The fourth chokepoint, util.try, reports its own failures directly
-- in sensors.lua -- no wrap needed, and one less function on a hot path.)
--
-- Three rules the wrappers follow, because they sit on live code paths:
--
--   * PASS EVERYTHING THROUGH UNCHANGED. A wrapper returns exactly what the
--     original returned. Callers branch on these values (events:emit's handler
--     count), so altering them would change behaviour.
--   * WRAP ONCE, AND UNWRAP CLEANLY. Originals are stashed on attach and put back
--     on detach, so toggling the log level at runtime cannot stack wrappers or
--     leave a dead one behind.
--   * COST NOTHING WHEN OFF. Everything here comes in two independent layers:
--       - the EVENT layer (task endings), active whenever logging is enabled at
--         all, because a failed task is what the user needs to know about;
--       - the TRACE layer, installed only at TRACE, because per-event and
--         per-manager dispatch tracing would drown a DEBUG log and wrapping a hot
--         function just to discard the record is pure overhead.
--     Below those thresholds the functions are the untouched originals -- not even
--     a wrapper frame to pay for.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.log_tap = ALB.log_tap or {}
local TAP = ALB.log_tap

TAP._orig = TAP._orig or {}          -- "owner.method" -> original function
TAP._trace_on = TAP._trace_on or false
TAP._errors_on = TAP._errors_on or false

TAP.TRACE_LEVEL = L.TRACE

-- Whether the dispatch-tracing layer is installed. The error layer is reported
-- separately because the two have different thresholds.
function TAP:attached() return self._trace_on end
function TAP:error_tap_attached() return self._errors_on end

--============================================================================
-- wrap helpers
--============================================================================
local function stash(key, owner, method)
	if TAP._orig[key] == nil then TAP._orig[key] = owner[method] end
	return TAP._orig[key]
end

local function restore(key, owner, method)
	local orig = TAP._orig[key]
	if orig ~= nil then
		owner[method] = orig
		TAP._orig[key] = nil
	end
end

--============================================================================
-- error layer -- guarded-call failures
--============================================================================
-- util.try reports its own failures directly (see sensors.lua), so there is
-- nothing to wrap here -- one less function on a hot path. What this layer does
-- own is task endings, which arrive as an event rather than a call.
local function attach_errors() end
local function detach_errors() end

--============================================================================
-- trace layer -- event bus
--============================================================================
-- Records the dispatch, not the payload: payloads hold unit references, and the
-- flight recorder keeps records for the whole session. The handler count is the
-- useful number -- an event firing into zero handlers is usually the bug, and an
-- emit with no subscribers at all is not worth a line.
local function attach_events()
	local E = ALB.events
	if not E then return end

	local emit = stash("events.emit", E, "emit")
	E.emit = function(self, name, data)
		local ran = emit(self, name, data)
		if ran and ran > 0 then
			L:trace(L.SUB.events, nil, "emit %s -> %d handler(s)", tostring(name), ran)
		end
		return ran
	end

	local queue = stash("events.queue", E, "queue")
	E.queue = function(self, name, data)
		L:trace(L.SUB.events, nil, "queue %s", tostring(name))
		return queue(self, name, data)
	end

	local pump = stash("events.pump", E, "pump")
	E.pump = function(self)
		local pending = self:queued_count()
		local ran = pump(self)
		if pending > 0 then
			L:trace(L.SUB.events, nil, "pump %d event(s) -> %d handler(s)", pending, ran)
		end
		return ran
	end
end

--============================================================================
-- trace layer -- manager registry
--============================================================================
-- The registry already profiles per-manager timing; what it did not do was say
-- how many managers ran, which is the first thing to check when a subsystem seems
-- inert. Per-manager *failures* are reported by the registry itself (see
-- core/registry.lua), not from here.
local function attach_registry()
	local R = ALB.registry
	if not R then return end
	local tick = stash("registry.tick", R, "tick")
	R.tick = function(self, t, dt)
		L:trace(L.SUB.registry, nil, "tick %d manager(s)", self:count())
		return tick(self, t, dt)
	end
end

--============================================================================
-- trace layer -- task registry
--============================================================================
-- Task instances are the coordinator's unit of work, so their start is the
-- backbone of any "what were the bots doing" investigation. Endings are reported
-- from the `alb_task_done` event the registry already emits, which means the
-- reporting works whether an instance ended through reconcile or a callback.
local function attach_tasks()
	local TK = ALB.tasks
	if not TK then return end
	local start = stash("tasks.start", TK, "start")
	TK.start = function(self, bot, cand, now)
		local inst = start(self, bot, cand, now)
		if inst then
			local ctx = (ALB.log_context and ALB.log_context.for_bot(bot, { task = inst.id }))
				or { task = inst.id }
			L:debug(L.SUB.tasks, ctx, "start %s on %s",
				tostring(cand and cand.type), tostring((cand and cand.resource) or "one-shot"))
		end
		return inst
	end
end

-- Subscribed rather than wrapped, and installed with the error layer rather than
-- the trace layer: a task that times out or is invalidated is a failure the user
-- should see at the default level.
local function subscribe_task_end()
	local E = ALB.events
	if not E then return end
	E:subscribe("alb_task_done", "log_tap", function(d)
		if type(d) ~= "table" then return end
		local reason = tostring(d.reason or "?")
		local ctx = { task = d.id or L.NONE }
		if reason == "done" then
			L:debug(L.SUB.tasks, ctx, "end %s: done", tostring(d.type))
		else
			L:warn(L.SUB.tasks, ctx, "end %s: %s", tostring(d.type), reason)
		end
	end)
end

--============================================================================
-- lifecycle
--============================================================================
function TAP:attach()
	if not self._errors_on then
		self._errors_on = true
		attach_errors()
		subscribe_task_end()
	end
	if not self._trace_on then
		self._trace_on = true
		attach_events()
		attach_registry()
		attach_tasks()
	end
end

function TAP:detach()
	self:_detach_trace()
	if self._errors_on then
		self._errors_on = false
		detach_errors()
		if ALB.events and ALB.events.unsubscribe then
			ALB.events:unsubscribe("alb_task_done", "log_tap")
		end
	end
end

-- Unwind only the dispatch-tracing layer, in reverse install order.
function TAP:_detach_trace()
	if not self._trace_on then return end
	self._trace_on = false
	if ALB.tasks then restore("tasks.start", ALB.tasks, "start") end
	if ALB.registry then restore("registry.tick", ALB.registry, "tick") end
	if ALB.events then
		restore("events.pump", ALB.events, "pump")
		restore("events.queue", ALB.events, "queue")
		restore("events.emit", ALB.events, "emit")
	end
end

-- Install exactly the layers the current level warrants. Called at load and from
-- config.lua on every settings change, so raising the log level mid-heist starts
-- tracing without a restart.
function TAP:reconfigure()
	if not L.enabled then
		self:detach()
		return
	end
	if not self._errors_on then
		self._errors_on = true
		attach_errors()
	end
	-- Re-asserted every time rather than only on the transition: the event bus is
	-- cleared on teardown (and by tests), which would otherwise silently drop this
	-- subscription for the rest of the session. subscribe() is idempotent by key.
	subscribe_task_end()
	if L:on(L.SUB.events, self.TRACE_LEVEL) then
		if not self._trace_on then
			self._trace_on = true
			attach_events()
			attach_registry()
			attach_tasks()
		end
	else
		self:_detach_trace()
	end
end

TAP:reconfigure()
