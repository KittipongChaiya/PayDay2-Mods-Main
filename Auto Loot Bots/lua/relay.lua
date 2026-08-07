-- Auto Loot Bots :: relay / chaining (opt-in)
--
-- On long transport routes, a second bot positioned closer to the drop-off can
-- finish the run faster. A carrying bot (A) heads to an available receiver (B);
-- when close it throws the bag (CopMovement:throw_bag) and B catches it (the
-- game's own _update_throw_link) and delivers the rest. Direct carry is always
-- preferred when it is competitive, and ANY failure falls back to direct:
--   * receiver strays / goes down / cools  -> cancel, A resumes direct delivery
--   * throw missed (bag not caught)         -> bag goes loose, scheduler reassigns
-- Off by default; only sensible in Loud (a receiver must be non-cool to catch).

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger
local util = ALB.util
local nav = ALB.nav
local bots = ALB.bots

ALB.relay = ALB.relay or {}
local R = ALB.relay

R._receivers = R._receivers or {}   -- receiver_key -> carrier_key (reserves the receiver)

local RELAY_TIMEOUT = 20            -- seconds before an unfinished relay is abandoned

function R:is_receiver(bot_key)
	return R._receivers[bot_key] ~= nil
end

local function receiver_ok(B, carrier)
	if not util.is_alive(B) or B == carrier then return false end
	if bots.is_incapacitated(B) or bots.is_player_commanded(B) then return false end
	if not bots.can_resume(B) then return false end
	if R:is_receiver(B:key()) then return false end
	if bots.is_carrying(B) then return false end
	return true
end

-- Move the carrier toward a handoff position with a tagged, interrupt-tolerant
-- objective (we drive the throw ourselves from distance, not on completion).
local function move_carrier_to(carrier, pos, bag_key)
	local nd = nav.data_from_pos(pos)
	if not nd then return false end
	local obj = {
		type = "free",
		haste = "run",
		pose = "stand",
		path_ahead = true,
		nav_seg = nd.nav_seg,
		area = nd.area,
		pos = nd.pos,
		action_duration = 1,
		interrupt_health = ALB.settings.persistent_carry and nil or ALB.C.carry_interrupt_health,
		destroy_clbk_key = false,
		alb_job = true,
		alb_phase = "relay",
		alb_bag_key = bag_key,
	}
	util.try(function() carrier:brain():set_objective(obj) end, "relay move")
	return true
end

-- Consider starting a relay for a carrying job. Returns true if the job is now
-- being handled by the relay system (so the controller skips normal delivery).
function R:maybe_start(job)
	if not ALB.settings.enable_relay then return false end
	if job.relay then return true end
	local A = job.bot_unit
	local bag = job.bag_unit
	if not util.is_alive(A) or not util.is_alive(bag) then return false end
	local dest = job.dest or ALB.controller:destination_for(bag:position(), nav.seg_of_unit(A))
	if not dest or not dest.nav or not dest.nav.nav_seg then return false end

	local A_seg = nav.seg_of_unit(A)
	local L_A = nav.route(A_seg, dest.nav.nav_seg, A:position(), dest.nav.pos)
	if not L_A.reachable or L_A.length < ALB.C.relay_min_route_len then return false end

	local best_b, best_cost, best_h
	for _, B in ipairs(bots.all_bots()) do
		if receiver_ok(B, A) then
			local B_seg = nav.seg_of_unit(B)
			local L_B = nav.route(B_seg, dest.nav.nav_seg, B:position(), dest.nav.pos)
			if L_B.reachable then
				local cost = util.dis(A:position(), B:position()) + L_B.length
				if cost <= ALB.C.relay_benefit_margin * L_A.length and (not best_cost or cost < best_cost) then
					best_cost, best_b, best_h = cost, B, B:position()
				end
			end
		end
	end
	if not best_b then return false end

	job.relay = { receiver = best_b, receiver_key = best_b:key(), dest = dest, h0 = best_h, start_t = TimerManager:game():time() }
	R._receivers[best_b:key()] = job.bot_key
	move_carrier_to(A, best_b:position(), job.bag_key)
	L:info(L.SUB.delivery, { bot = job.bot_key, task = job.id, bag = job.bag_key },
		"starting relay to %s", tostring(best_b:key()))
	return true
end

-- Per-tick monitoring of an active relay.
function R:update(job)
	local rl = job.relay
	if not rl then return end
	local A = job.bot_unit
	local B = rl.receiver

	-- Abort conditions -> fall back to direct delivery.
	if not util.is_alive(A) or not bots.carried_bag(A) then R:_cancel(job); return end
	if not R:_receiver_continuable(B, rl) then R:_cancel(job); return end
	if (TimerManager:game():time() - rl.start_t) > RELAY_TIMEOUT then
		L:warn(L.SUB.delivery, { bot = job.bot_key, task = job.id, bag = job.bag_key },
			"relay timed out; reverting to direct delivery")
		R:_cancel(job)
		return
	end

	if util.dis(A:position(), B:position()) <= ALB.C.relay_catch_gap then
		-- Deterministic handoff: move the bag straight from carrier A to receiver B
		-- (the vanilla physics catch window is unreliable). B then delivers it via
		-- the controller's resume path. If anything fails, reconcile/find_loose
		-- recover the bag, so it can never be stranded.
		local bag = bots.carried_bag(A)
		if bag and bag.carry_data then
			local cd = bag:carry_data()
			util.try(function()
				if cd.is_linked_to_unit and cd:is_linked_to_unit() then cd:unlink() end
				cd:link_to(B)
			end, "relay handoff")
		end
		L:info(L.SUB.delivery, { bot = job.bot_key, task = job.id, bag = job.bag_key },
			"relay handoff to %s", tostring(rl.receiver_key))
		if ALB.events then ALB.events:emit("alb_relay", { from = job.bot_key, to = rl.receiver_key }) end
		R:_release(job)
		ALB.jobs:_finish(job)
	else
		-- Keep the carrier heading to the (live) receiver position if it drifted
		-- off the relay objective (e.g. after a combat interrupt).
		local obj = bots.current_objective(A)
		if not (obj and obj.alb_phase == "relay") and bots.can_resume(A) then
			move_carrier_to(A, B:position(), job.bag_key)
		end
	end
end

-- Receiver still viable to keep the relay going? (looser than receiver_ok: B is
-- allowed to be our own reserved receiver, but must not have wandered far.)
function R:_receiver_continuable(B, rl)
	if not util.is_alive(B) then return false end
	if bots.is_incapacitated(B) or bots.is_player_commanded(B) then return false end
	if bots.is_carrying(B) then return false end
	-- Cancel if the receiver has strayed far from where the relay was planned.
	if rl.h0 and util.dis(B:position(), rl.h0) > ALB.C.relay_min_route_len then return false end
	return true
end

function R:_release(job)
	if job.relay and job.relay.receiver_key then
		R._receivers[job.relay.receiver_key] = nil
	end
	job.relay = nil
end

-- Cancel a relay and let the carrier resume a normal direct delivery.
function R:_cancel(job)
	R:_release(job)
	local A = job.bot_unit
	if util.is_alive(A) and bots.carried_bag(A) and bots.can_resume(A) then
		job.phase = "carry_interrupted"
		ALB.jobs:_issue_deliver(job)
	end
end

-- Drop any receiver reservations whose carrier job vanished (safety net).
function R:reconcile()
	for receiver_key, carrier_key in pairs(R._receivers) do
		local job = ALB.jobs.by_bot[carrier_key]
		if not job or not job.relay then
			R._receivers[receiver_key] = nil
		end
	end
end
