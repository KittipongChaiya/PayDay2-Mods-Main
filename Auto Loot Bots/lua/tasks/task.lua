-- Auto Loot Bots :: generalised task-type registry (v4 core)
--
-- v2/v3 could only assign one kind of work: carry a loot bag (jobs.lua). v4 lets
-- many behaviour modules contribute *task types* -- repair a drill, place an ECM,
-- operate an interaction, deploy a bag, cover a location -- through one uniform
-- contract, so the mission coordinator can price and assign them all against the
-- same pool of bots with the same optimal solver.
--
-- A task *type* is a descriptor:
--   id         unique string
--   candidates fn(ctx) -> list of candidate task tables (this scan's opportunities)
--   cost       fn(bot, candidate, ctx) -> number  (lower is better; solver minimises)
--   execute    fn(bot, candidate) -> truthy on success
--   can_assign fn(bot, candidate, ctx) -> bool   (optional; default true)
--   enabled    bool | fn(ctx) -> bool            (optional; default true -- a module
--              gates itself here from its setting so the coordinator stays generic)
--
-- Crucial invariant (Phase 0): with no types registered, candidates() is empty, so
-- the coordinator does nothing and the v3 loot flow is byte-for-byte unchanged.
-- Every type callback is pcall-guarded, so one module's failing sensor/executor
-- degrades that type to "no work" without breaking assignment of the others.
--
-- Pure Lua: registry + aggregation run headless; the actual game effects live in
-- each type's execute (added by later phases).

local ALB = _G.AutoLootBots

ALB.tasks = ALB.tasks or {}
local TK = ALB.tasks

TK._list = TK._list or {}     -- descriptors in registration order
TK._byid = TK._byid or {}     -- id -> descriptor
TK._active = TK._active or {} -- resource_key -> live task instance

-- v4.1: instances are indexed by resource, but a resource changes hands, so it
-- cannot identify a *unit of work* across its lifetime. This sequence gives every
-- instance an identity that stays put from assignment to completion, which is what
-- the diagnostics layer reports as `task` and what task-lifetime metrics key on.
TK._next_instance = TK._next_instance or 0

function TK:_next_id()
	self._next_instance = self._next_instance + 1
	return self._next_instance
end

local function is_alive(u)
	local a = rawget(_G, "alive")
	if a then return a(u) and true or false end
	return u ~= nil
end

local function is_enabled(desc, ctx)
	local e = desc.enabled
	if e == nil then return true end
	if type(e) == "function" then
		local ok, res = pcall(e, ctx)
		return (ok and res) and true or false
	end
	return e and true or false
end

-- Register (or replace, idempotent by id) a task type. Rejects a descriptor that
-- is missing any required field. Returns the stored descriptor, or nil if invalid.
function TK:register_type(desc)
	if type(desc) ~= "table" then return nil end
	if type(desc.id) ~= "string" or desc.id == "" then return nil end
	if type(desc.candidates) ~= "function" then return nil end
	if type(desc.cost) ~= "function" then return nil end
	if type(desc.execute) ~= "function" then return nil end
	local existing = self._byid[desc.id]
	if existing then
		-- replace in place, preserving registration order
		for i, d in ipairs(self._list) do
			if d.id == desc.id then self._list[i] = desc break end
		end
	else
		self._list[#self._list + 1] = desc
	end
	self._byid[desc.id] = desc
	return desc
end

function TK:get(id) return self._byid[id] end
function TK:types() return self._list end

function TK:count() return #self._list end

-- Aggregate this scan's candidate tasks across every enabled type, tagging each
-- with `type` (the type id) and `_type` (its descriptor) so cost/can_assign/execute
-- can dispatch. A type whose candidates() throws contributes nothing; the rest are
-- unaffected. Returns a fresh flat list (empty when nothing is registered/enabled).
function TK:candidates(ctx)
	local out = {}
	for _, desc in ipairs(self._list) do
		if is_enabled(desc, ctx) then
			local ok, list = pcall(desc.candidates, ctx)
			if ok and type(list) == "table" then
				for _, cand in ipairs(list) do
					if type(cand) == "table" then
						cand.type = desc.id
						cand._type = desc
						out[#out + 1] = cand
					end
				end
			elseif not ok then
				ALB.logger:warn(ALB.logger.SUB.tasks, nil,
					"type '%s' candidates failed: %s", desc.id, tostring(list))
			end
		end
	end
	return out
end

-- Price a candidate for a bot (guarded). Returns nil when the type's cost errors or
-- the candidate is untagged, which the coordinator reads as "not assignable".
function TK:cost(bot, cand, ctx)
	local desc = cand and cand._type
	if not desc then return nil end
	local ok, c = pcall(desc.cost, bot, cand, ctx)
	if ok and type(c) == "number" then return c end
	return nil
end

-- Whether `bot` may take `cand` right now. Defaults to true when the type declares
-- no predicate; a throwing predicate is treated as "no" (fail safe).
function TK:can_assign(bot, cand, ctx)
	local desc = cand and cand._type
	if not desc then return false end
	if type(desc.can_assign) ~= "function" then return true end
	local ok, res = pcall(desc.can_assign, bot, cand, ctx)
	return (ok and res) and true or false
end

-- Execute a candidate on a bot (guarded). `inst` (may be nil) is the live task
-- instance, passed so a type's execute can stash it and have its objective
-- callbacks report status (inst.phase = "done"/"failed"). Returns truthy on
-- success, false if the type's executor errors or the candidate is untagged.
function TK:execute(bot, cand, inst)
	local desc = cand and cand._type
	if not desc then return false end
	local ok, res = pcall(desc.execute, bot, cand, inst)
	if not ok then
		ALB.logger:warn(ALB.logger.SUB.tasks, nil,
			"type '%s' execute failed: %s", tostring(cand.type), tostring(res))
		return false
	end
	return res
end

--== task-instance lifecycle =================================================
-- The generalised execution layer: start() claims a candidate's resource and runs
-- it, tracking a live instance; reconcile() ends finished/invalid/timed-out
-- instances and releases their claim. Drill/ECM/interaction/deploy task types ride
-- on this rather than each re-implementing the loot job's pickup/deliver machinery.

-- Begin executing `cand` for `bot` at time `now`. A candidate with a `resource`
-- key is claimed on the blackboard (refused if another owner holds it) and tracked
-- as an active instance; a resource-less candidate is a one-shot execute. Returns
-- the instance (or a {phase="done"} marker for one-shots), or nil if the resource
-- was taken or execute failed (claim released).
function TK:start(bot, cand, now)
	local res = cand.resource
	local bkey = bot:key()
	local bb = ALB.blackboard
	if res == nil then
		return self:execute(bot, cand, nil) and { phase = "done", id = self:_next_id() } or nil
	end
	if bb and not bb:claim(res, bkey) then return nil end
	local inst = {
		id = self:_next_id(),
		bot = bot, bot_key = bkey, cand = cand, type = cand.type,
		resource = res, phase = "active", started = now or 0,
	}
	if not self:execute(bot, cand, inst) then
		if bb then bb:release(res) end
		return nil
	end
	self._active[res] = inst
	return inst
end

-- Guarded predicate eval; returns `fallback` on error so a throwing is_valid keeps
-- the task (fallback true = still valid) and a throwing is_done doesn't end it
-- (fallback false = not done).
function TK:_pred(fn, inst, ctx, fallback)
	local ok, res = pcall(fn, inst, ctx)
	if not ok then return fallback end
	return res and true or false
end

-- Sweep active instances, ending and releasing any that are finished (a callback
-- set phase done/failed), completed (the type's is_done predicate), invalid (its
-- is_valid predicate -- e.g. the bot died), or past the task timeout. Calls the
-- type's optional on_end(inst, reason) for cleanup before releasing the claim.
function TK:reconcile(now, ctx)
	local bb = ALB.blackboard
	for res, inst in pairs(self._active) do
		local desc = self._byid[inst.type]
		local ended, reason = false, nil
		if inst.phase == "done" or inst.phase == "failed" then
			ended, reason = true, inst.phase
		elseif desc and type(desc.is_valid) == "function" and not self:_pred(desc.is_valid, inst, ctx, true) then
			ended, reason = true, "invalid"
		elseif desc and type(desc.is_done) == "function" and self:_pred(desc.is_done, inst, ctx, false) then
			ended, reason = true, "done"
		else
			local timeout = (desc and desc.timeout) or (ALB.C and ALB.C.task_timeout) or 30
			if (now or 0) - (inst.started or 0) > timeout then ended, reason = true, "timeout" end
		end
		if ended then
			if desc and type(desc.on_end) == "function" then pcall(desc.on_end, inst, reason) end
			self:_clear_bot_objective(inst)
			if bb then bb:release(res) end
			self._active[res] = nil
			if ALB.events and ALB.events.emit then
					-- v4.1: carry the instance id so a diagnostics consumer can join this
					-- ending back to the "start" record for the same unit of work.
				ALB.events:emit("alb_task_done",
					{ id = inst.id, type = inst.type, reason = reason })
			end
		end
	end
end

-- When a task instance ends, revoke the bot's lingering `type="free"` task
-- objective if it is still ours (tagged alb_task). Without this, sensors.lua's
-- can_take_new_job keeps excluding the bot (it sees an alb_task objective), so a
-- timed-out or invalidated task would strand the bot outside the loot pool. Fully
-- guarded: a bot without a brain (headless tests) or whose objective is no longer
-- ours is left untouched. Shared by every task type.
function TK:_clear_bot_objective(inst)
	local bot = inst and inst.bot
	if not bot then return end
	pcall(function()
		if not is_alive(bot) then return end
		local brain = bot.brain and bot:brain()
		if not brain then return end
		local obj = brain.objective and brain:objective()
		if obj and obj.alb_task then brain:set_objective(nil) end
	end)
end

-- Is at least one registered task type currently enabled? Lets the coordinator
-- skip the per-scan bot gather entirely when every module is off (true inertness).
function TK:any_enabled(ctx)
	for _, desc in ipairs(self._list) do
		if is_enabled(desc, ctx) then return true end
	end
	return false
end

function TK:active_count()
	local n = 0
	for _ in pairs(self._active) do n = n + 1 end
	return n
end

function TK:is_active(resource) return self._active[resource] ~= nil end

-- Drop all live instances (heist teardown / reset) without touching registrations.
function TK:reset_active() self._active = {} end

-- Full reset of the registry (tests / hot-reload).
function TK:clear()
	self._list = {}
	self._byid = {}
	self._active = {}
end
