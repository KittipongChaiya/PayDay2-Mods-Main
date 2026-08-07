-- Auto Loot Bots :: assignment index + per-bot job state machine
--
-- assignment  the reservation index (no two bots on one bag) + anti-loop counters
-- jobs        the pickup -> deliver -> deposit lifecycle, built on vanilla
--             brain:set_objective chains and CarryData linking.
--
-- Objectives are the proven v1 shape (type="free" with nav_seg/pos +
-- complete/fail callbacks); v2 only changes how the DELIVER destination is
-- chosen (route-aware, via the controller's cached destination list).

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger

-- Build a log context for a bot involved in a job. Delegates to the shared
-- context provider when it is loaded and degrades to the raw key otherwise, so
-- jobs.lua stays loadable on its own in the headless suite.
local function ctx_for(bot, over)
	local C = ALB.log_context
	if C and C.for_bot then return C.for_bot(bot, over) end
	local ctx = over or {}
	local ok, key = pcall(function() return bot:key() end)
	if ok then ctx.bot = key end
	return ctx
end
local util = ALB.util
local bots = ALB.bots
local nav = ALB.nav

--============================================================================
-- assignment -- reservation index
--============================================================================
ALB.assignment = ALB.assignment or { reserved = {}, bot_bag = {}, deposit_attempts = {}, stage_attempts = {} }
local A = ALB.assignment
A.stage_attempts = A.stage_attempts or {}

function A:reserve(bag_key, bot_key)
	self.reserved[bag_key] = bot_key
	self.bot_bag[bot_key] = bag_key
end

function A:release_bag(bag_key)
	local bot_key = self.reserved[bag_key]
	self.reserved[bag_key] = nil
	if bot_key and self.bot_bag[bot_key] == bag_key then
		self.bot_bag[bot_key] = nil
	end
end

function A:is_bag_reserved(bag_key)
	return self.reserved[bag_key] ~= nil
end

function A:reserver_of(bag_key)
	return self.reserved[bag_key]
end

-- A bag dropped at a drop-off this many times yet still loose is treated as
-- un-securable and left alone, so a bot can never ferry it in an endless loop.
function A:note_deposit(bag_key)
	local n = (self.deposit_attempts[bag_key] or 0) + 1
	self.deposit_attempts[bag_key] = n
	return n
end

function A:deposits_exhausted(bag_key)
	return (self.deposit_attempts[bag_key] or 0) >= ALB.C.max_deposit_attempts
end

-- v3: staging hop counter, so a bag is broken into at most a few forward hops and
-- always progresses toward the drop-off rather than being staged indefinitely.
function A:note_stage(bag_key)
	local n = (self.stage_attempts[bag_key] or 0) + 1
	self.stage_attempts[bag_key] = n
	return n
end

function A:stage_exhausted(bag_key)
	return (self.stage_attempts[bag_key] or 0) >= (ALB.C.max_stage_hops or 3)
end

--============================================================================
-- jobs -- per-bot state machine
--============================================================================
ALB.jobs = ALB.jobs or { by_bot = {} }
local J = ALB.jobs

-- v4.1: jobs are indexed by bot, but a bag can pass between bots and a bot can
-- finish one job and start another, so the index cannot identify a *haul* over
-- its lifetime. This sequence gives every job an identity that survives both,
-- which is what the diagnostics layer reports as `task`.
J._next_job = J._next_job or 0

function J:_next_id()
	self._next_job = self._next_job + 1
	return self._next_job
end

-- How many loot jobs are live. Used by diagnostics (the controller reports it on
-- deactivation, the debug commands dump it); the loot flow itself never asks.
function J:_count()
	local n = 0
	for _ in pairs(self.by_bot) do n = n + 1 end
	return n
end

-- Interrupt profile while EMPTY-HANDED (fetching).
local function pickup_interrupt()
	if ALB.settings.persistent_carry then
		return nil, ALB.C.carry_interrupt_health
	end
	return ALB.C.pickup_interrupt_dis, ALB.C.carry_interrupt_health
end

-- Interrupt profile while CARRYING.
local function carry_interrupt()
	if ALB.settings.persistent_carry then
		return nil, nil
	end
	return nil, ALB.C.carry_interrupt_health
end

function J:_pickup_objective(job, nav_data)
	local idis, ihealth = pickup_interrupt()
	return {
		type = "free",
		haste = "run",
		pose = "crouch",
		path_ahead = true,
		nav_seg = nav_data.nav_seg,
		area = nav_data.area,
		pos = nav_data.pos,
		action_duration = ALB.C.pickup_pause,
		interrupt_dis = idis,
		interrupt_health = ihealth,
		destroy_clbk_key = false,
		complete_clbk = function(unit) ALB.jobs:on_pickup_complete(unit) end,
		fail_clbk = function(unit) ALB.jobs:on_pickup_fail(unit) end,
		alb_job = true,
		alb_phase = "pickup",
		alb_bag_key = job.bag_key,
	}
end

function J:_deliver_objective(job, dest)
	local idis, ihealth = carry_interrupt()
	return {
		type = "free",
		haste = "run",
		pose = "stand",
		path_ahead = true,
		nav_seg = dest.nav.nav_seg,
		area = dest.nav.area,
		pos = dest.nav.pos,
		interrupt_dis = idis,
		interrupt_health = ihealth,
		destroy_clbk_key = false,
		complete_clbk = function(unit) ALB.jobs:on_deliver_complete(unit) end,
		fail_clbk = function(unit) ALB.jobs:on_deliver_fail(unit) end,
		alb_job = true,
		alb_phase = "deliver",
		alb_bag_key = job.bag_key,
	}
end

-- Begin a fetch: bot walks to the bag, then links it (pickup complete).
function J:start_pickup(bot, bag_desc)
	local nav_data = nav.data_from_pos(bag_desc.pos)
	if not nav_data then
		L:debug(L.SUB.nav, { bag = bag_desc.key }, "bag is unreachable; skipping")
		return false
	end
	local bot_key = bot:key()
	local job = {
		id = self:_next_id(),
		bot_unit = bot,
		bot_key = bot_key,
		bag_unit = bag_desc.unit,
		bag_key = bag_desc.key,
		phase = "pickup",
	}
	local obj = self:_pickup_objective(job, nav_data)
	if bot:brain().is_available_for_assignment then
		local ok, avail = pcall(function() return bot:brain():is_available_for_assignment(obj) end)
		if ok and not avail then return false end
	end
	self.by_bot[bot_key] = job
	A:reserve(bag_desc.key, bot_key)
	util.try(function() bot:brain():set_objective(obj) end, "set pickup objective")
	L:info(L.SUB.jobs, ctx_for(bot, { task = job.id, bag = bag_desc.key }), "assigned: fetch")
	return true
end

-- Send a carrying bot to the current best (route-aware) drop-off.
function J:_issue_deliver(job)
	local unit = job.bot_unit
	if not util.is_alive(unit) then
		self:_recover_and_finish(job)
		return
	end
	local bag = job.bag_unit
	local from = util.is_alive(bag) and bag:position() or unit:position()
	local from_seg = nav.seg_of_unit(unit)
	local dest = ALB.controller:destination_for(from, from_seg)
	if not dest then
		-- Log on ENTRY to the holding state, not on every scan while it lasts.
		-- This is re-checked continuously, so a mission that offers no drop-off for
		-- three minutes previously produced hundreds of identical WARN lines and
		-- buried everything else in the log. Same principle as the mode gate: name
		-- the reason once, when it changes.
		if job.phase ~= "await_dest" then
			L:warn(L.SUB.jobs, ctx_for(unit, { task = job.id, bag = job.bag_key }),
				"no reachable drop-off; holding")
		end
		job.phase = "await_dest"
		return
	end
	-- Bound delivery starts so an unreachable drop-off is eventually abandoned
	-- rather than retried forever. Combat interrupts don't count (bot unavailable
	-- then, so we never reach here).
	job.deliver_attempts = (job.deliver_attempts or 0) + 1
	if job.deliver_attempts > ALB.C.max_deliver_retries then
		L:warn(L.SUB.jobs, ctx_for(unit, { task = job.id, bag = job.bag_key }),
			"giving up delivery after %d attempt(s): drop-off unreachable", job.deliver_attempts)
		A:note_deposit(job.bag_key)
		self:_recover_and_finish(job)
		return
	end
	job.dest = dest
	job.phase = "deliver"
	local obj = self:_deliver_objective(job, dest)
	util.try(function() unit:brain():set_objective(obj) end, "set deliver objective")
	L:info(L.SUB.jobs, ctx_for(unit, { task = job.id, bag = job.bag_key }),
		"delivering to %s (attempt %d)", tostring(dest.kind), job.deliver_attempts)
end

function J:on_pickup_complete(unit)
	local job = self.by_bot[unit:key()]
	if not job then return end
	local bag = job.bag_unit
	if not util.is_alive(bag) then
		self:_finish(job)
		return
	end
	local cd = bag.carry_data and bag:carry_data()
	if not cd then
		self:_finish(job)
		return
	end
	if (cd.is_linked_to_unit and cd:is_linked_to_unit()) or (cd.value and cd:value() <= 0) then
		self:_finish(job)
		return
	end
	util.try(function() cd:link_to(unit) end, "link_to")
	self:_issue_deliver(job)
end

function J:on_pickup_fail(unit)
	local job = self.by_bot[unit:key()]
	if not job then return end
	L:warn(L.SUB.jobs, ctx_for(job.bot_unit, { task = job.id, bag = job.bag_key }),
		"fetch failed; releasing the bag")
	self:_finish(job)
end

function J:on_deliver_complete(unit)
	local job = self.by_bot[unit:key()]
	if not job then return end
	-- v3: a staging hop -- drop the bag at the forward point (don't secure) so the
	-- scheduler can assign the next leg to a better-placed bot.
	if job.staging and ALB.delivery and ALB.delivery.drop_at_staging then
		ALB.delivery:drop_at_staging(unit, job)
		self:_finish(job)
		return
	end
	-- Capture the bag value before securing (deposit zeroes it) for stats.
	local value = 0
	if util.is_alive(job.bag_unit) then
		local cd = job.bag_unit.carry_data and job.bag_unit:carry_data()
		if cd and cd.value then value = cd:value() or 0 end
	end
	ALB.deposit:execute(unit, job.bag_unit, job.dest)
	if ALB.events then ALB.events:emit("alb_delivered", { bot_key = job.bot_key, value = value }) end
	self:_finish(job)
end

function J:on_deliver_fail(unit)
	local job = self.by_bot[unit:key()]
	if not job then return end
	job.phase = "carry_interrupted"
	L:info(L.SUB.combat, ctx_for(job.bot_unit, { task = job.id, bag = job.bag_key }),
		"delivery interrupted by combat; will resume")
end

function J:_finish(job)
	self.by_bot[job.bot_key] = nil
	A:release_bag(job.bag_key)
end

function J:_recover_and_finish(job)
	local bag = job.bag_unit
	if util.is_alive(bag) then
		local cd = bag.carry_data and bag:carry_data()
		if cd and cd.is_linked_to_unit and cd:is_linked_to_unit() then
			util.try(function() cd:unlink() end, "recover unlink")
		end
	end
	self:_finish(job)
end

-- Adopt a carried bag that has no job (player-thrown, or a job we lost), unless
-- another bot's job already owns it.
function J:adopt(bot, carried)
	local bot_key = bot:key()
	if self.by_bot[bot_key] then return self.by_bot[bot_key] end
	local carried_key = carried:key()
	local owner = A:reserver_of(carried_key)
	if owner and owner ~= bot_key then return nil end
	local job = {
		id = self:_next_id(),
		bot_unit = bot,
		bot_key = bot_key,
		bag_unit = carried,
		bag_key = carried_key,
		phase = "carry_interrupted",
	}
	self.by_bot[bot_key] = job
	A:reserve(carried_key, bot_key)
	return job
end

-- v3: re-issue the objective for a job's current phase, forcing vanilla to
-- recompute a fresh path. Used by the navigation manager to recover a bot that
-- has wedged en route. Reuses the same objective builders as the normal flow, so
-- the recovered objective is identical to the original -- just re-pathed. A
-- deliver re-issue counts as a bounded retry (via _issue_deliver); a pickup
-- re-issue does not touch the deliver budget. Returns true if re-issued.
function J:reissue_current(job)
	local bot = job.bot_unit
	if not util.is_alive(bot) then return false end
	if bots.is_incapacitated(bot) or bots.is_player_commanded(bot) then return false end
	if job.phase == "pickup" then
		local bag = job.bag_unit
		if not util.is_alive(bag) then return false end
		local nav_data = nav.data_from_pos(bag:position())
		if not nav_data then return false end
		local obj = self:_pickup_objective(job, nav_data)
		util.try(function() bot:brain():set_objective(obj) end, "reissue pickup")
		return true
	end
	-- deliver / carry phases: recompute the best drop-off and re-path to it.
	if util.is_alive(job.bag_unit) or bots.is_carrying(bot) then
		self:_issue_deliver(job)
		return true
	end
	return false
end

-- v3: re-point a carrying bot to the current best drop-off WITHOUT counting it as
-- a failed deliver retry (used for moving-target tracking and redistribution --
-- the target changed, the bot didn't fail). Recomputes the best drop-off live.
function J:refresh_deliver(job)
	local unit = job.bot_unit
	if not util.is_alive(unit) or job.staging then return false end
	local bag = job.bag_unit
	local from = util.is_alive(bag) and bag:position() or unit:position()
	local from_seg = nav.seg_of_unit(unit)
	local dest = ALB.controller:destination_for(from, from_seg)
	if not dest then return false end
	job.dest = dest
	job.phase = "deliver"
	local obj = self:_deliver_objective(job, dest)
	util.try(function() unit:brain():set_objective(obj) end, "refresh deliver")
	return true
end

-- v3: send a carrying bot to a forward STAGING point instead of the final
-- drop-off. On arrival the delivery manager drops the bag there (see
-- on_deliver_complete), and the scheduler picks up the next hop.
function J:issue_staging(job, point)
	local unit = job.bot_unit
	if not util.is_alive(unit) then return false end
	local nd = nav.data_from_pos(point)
	if not nd or not nd.nav_seg then return false end
	job.staging = point
	job.phase = "deliver"
	job.dest = { pos = nd.pos, nav = nd, kind = "staging" }
	local obj = self:_deliver_objective(job, job.dest)
	util.try(function() unit:brain():set_objective(obj) end, "issue staging")
	return true
end

-- Prune/repair jobs each tick and recover bags from downed/dead carriers.
function J:reconcile()
	for _, job in pairs(self.by_bot) do
		local bot = job.bot_unit
		local bag = job.bag_unit
		local bag_alive = util.is_alive(bag)
		local cd = bag_alive and bag.carry_data and bag:carry_data() or nil
		local bag_secured = (not bag_alive) or (cd and cd.value and cd:value() <= 0)
		if bag_secured then
			self:_finish(job)
		elseif not util.is_alive(bot) then
			self:_recover_and_finish(job)
		elseif bots.is_incapacitated(bot) then
			self:_recover_and_finish(job)
		elseif job.phase == "pickup" and bots.is_player_commanded(bot) then
			self:_finish(job)
		elseif job.phase ~= "pickup" then
			-- Past pickup the bot should still be carrying THIS bag. If not (e.g.
			-- the player recalled it and it threw the bag), release the job so the
			-- now-loose bag can be re-assigned.
			if bots.carried_bag(bot) ~= bag then
				self:_finish(job)
			end
		end
	end
end

function J:active_count()
	local n = 0
	for _ in pairs(self.by_bot) do n = n + 1 end
	return n
end

--============================================================================
-- v5.7: what a bot is in the middle of
--============================================================================
-- Registered with the suspension layer rather than read by it, so core/ never has
-- to know that loot jobs exist. Loot registers first, which makes a haul the
-- primary answer for a bot that somehow has both -- a bag in hand is the thing
-- most expensive to lose track of.
--
-- Everything returned is a string or a number. The resume point crosses the public
-- API to an external mod, and handing another mod a live job table would let it
-- mutate our state by accident, while handing it an engine key would crash
-- anything that tried to print it.

-- The lifecycle phase names the job carries, mapped to the resume kinds the
-- provider contract publishes. Staging is checked before the phase because a
-- staging hop rides on the `deliver` phase but resumes to a different place.
function J:resume_point_for(bot_key)
	local job = self.by_bot[bot_key]
	if not job then return nil end
	local kind
	if job.phase == "pickup" then
		kind = "loot_pickup"
	elseif job.phase == "await_dest" then
		kind = "loot_await_dest"
	elseif job.staging then
		kind = "loot_staging"
	else
		-- deliver, carry_interrupted, and anything else past pickup: the bot is
		-- holding a bag and the work left is to get it somewhere.
		kind = "loot_deliver"
	end
	return {
		kind = kind,
		job_id = job.id,
		bag_key = job.bag_key ~= nil and tostring(job.bag_key) or nil,
		phase = tostring(job.phase),
		dest_kind = job.dest and tostring(job.dest.kind) or nil,
		attempts = job.deliver_attempts or 0,
	}
end

if ALB.suspension and ALB.suspension.register_source then
	ALB.suspension:register_source("loot", function(bot_key)
		return ALB.jobs:resume_point_for(bot_key)
	end)
end
