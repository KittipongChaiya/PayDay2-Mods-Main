-- Auto Loot Bots :: delivery manager (v3 cooperative logistics)
--
-- Watches in-flight carriers and adjusts their delivery when the world changes,
-- on top of the v2 direct-delivery flow (which still runs from the controller):
--   * moving target   -- if the drop-off (a driving van / boat / heli) has moved
--                        far since the objective was issued, re-path to it. This
--                        does NOT count as a failed deliver retry -- the target
--                        moved, the bot didn't fail.
--   * redistribution   -- on an escape/objective/secure change, if a meaningfully
--                        better drop-off is now reachable, switch to it.
--   * staging (opt-in)  -- break a very long haul into cooperative hops: drop the
--                        bag at a safe forward point and let the scheduler assign
--                        the next leg. Hop count is capped so bags always progress.
--
-- Note on relay chains: multi-hop bot-to-bot relays already emerge from the v2
-- design -- a receiver that catches a bag becomes a carrier that can itself relay
-- again on the next scan. Staging adds the ground-drop variant of the same idea.

local ALB = _G.AutoLootBots

ALB.delivery = ALB.delivery or ALB.Manager.new("delivery")
local DEL = ALB.delivery

DEL._dirty = false

local function dest_pos(job)
	local d = job.dest
	return d and (d.pos or (d.nav and d.nav.pos)) or nil
end

-- Called from the controller's carrier-resume for a bot already delivering.
-- Returns true if it retargeted the bot this scan (so resume leaves it alone).
function DEL:maybe_adjust(bot, job)
	if job.phase ~= "deliver" or not job.dest then return false end
	if job.staging then return false end -- already heading to a staging drop

	local dpos = dest_pos(job)

	-- Moving target: the drop-off relocated far enough to warrant a re-path.
	if job._deliver_dest_pos and ALB.navigation
		and ALB.navigation.target_moved(job._deliver_dest_pos, dpos, ALB.C.moving_target_refresh) then
		if ALB.jobs:refresh_deliver(job) then
			job._deliver_dest_pos = dest_pos(job)
			return true
		end
	end
	job._deliver_dest_pos = job._deliver_dest_pos or dpos

	-- Redistribution: after a change event, is a much better drop-off available?
	if self._dirty then
		local from = ALB.util.is_alive(job.bag_unit) and job.bag_unit:position() or bot:position()
		local from_seg = ALB.nav.seg_of_unit(bot)
		local best = ALB.controller:destination_for(from, from_seg)
		if best and best.nav and best.nav.nav_seg and best ~= job.dest and job.dest.nav then
			local cur_r = ALB.nav.route(from_seg, job.dest.nav.nav_seg, from, job.dest.nav.pos)
			local best_r = best._route or ALB.nav.route(from_seg, best.nav.nav_seg, from, best.nav.pos)
			if cur_r and best_r and ALB.redistribution.should_switch(cur_r.length, best_r.length, ALB.C.redistribute_margin) then
				if ALB.jobs:refresh_deliver(job) then
					job._deliver_dest_pos = dest_pos(job)
					return true
				end
			end
		end
	end

	-- Staging (opt-in): break an over-long haul into a forward hop.
	if ALB.settings.enable_staging and self:_maybe_stage(bot, job) then
		return true
	end
	return false
end

function DEL:_maybe_stage(bot, job)
	if ALB.assignment:stage_exhausted(job.bag_key) then return false end
	local from_seg = ALB.nav.seg_of_unit(bot)
	local dest = job.dest
	if not (from_seg and dest.nav and dest.nav.nav_seg) then return false end
	local r = ALB.nav.route(from_seg, dest.nav.nav_seg, bot:position(), dest.nav.pos)
	if not r.reachable or not ALB.staging.should_stage(r.length, { min_route = ALB.C.stage_min_route }) then
		return false
	end
	local nodes = ALB.nav.coarse_nodes(from_seg, dest.nav.nav_seg, bot:position(), dest.nav.pos)
	if not nodes then return false end
	local point = ALB.staging.pick_point(nodes, dest.nav.pos, {
		frac = ALB.C.stage_frac,
		progress_min = ALB.C.stage_progress_min,
		is_safe = function(p)
			local d = ALB.nav.data_from_pos(p)
			return d and ALB.nav.seg_safe(d.nav_seg)
		end,
	})
	if not point then return false end
	ALB.assignment:note_stage(job.bag_key)
	if ALB.jobs:issue_staging(job, point) then
		ALB.logger:info(ALB.logger.SUB.delivery, { task = job.id, bag = job.bag_key },
			"staging the bag forward")
		if ALB.events then ALB.events:emit("alb_staged", { bag_key = job.bag_key }) end
		return true
	end
	return false
end

-- Drop a staged bag at its forward point (unlink + reposition). It becomes loose
-- there and re-enters the scheduler for the next hop. Vanilla-synced, host-safe.
function DEL:drop_at_staging(unit, job)
	local bag = job.bag_unit
	if not ALB.util.is_alive(bag) then return end
	local cd = bag.carry_data and bag:carry_data()
	if not cd then return end
	if cd.is_linked_to_unit and cd:is_linked_to_unit() then
		ALB.util.try(function() cd:unlink() end, "staging unlink")
	end
	local p = job.staging
	if p and cd.set_position_and_throw then
		ALB.util.try(function() cd:set_position_and_throw(p, Vector3(0, 0, 0), 0) end, "staging drop")
	end
end

function DEL:on_start()
	self._dirty = false
	local E = ALB.events
	if E then
		local function mark() DEL._dirty = true end
		E:subscribe("escape_changed", "delivery", mark)
		E:subscribe("destinations_changed", "delivery", mark)
		E:subscribe("bag_secured", "delivery", mark)
	end
end

function DEL:on_stop()
	local E = ALB.events
	if E then
		E:unsubscribe("escape_changed", "delivery")
		E:unsubscribe("destinations_changed", "delivery")
		E:unsubscribe("bag_secured", "delivery")
	end
end

-- Runs after the resume phase each scan; clears the change flag so one change
-- drives exactly one redistribution pass.
function DEL:tick()
	self._dirty = false
end

if ALB.registry then ALB.registry:register(DEL) end
