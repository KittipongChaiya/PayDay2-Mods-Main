-- Auto Loot Bots :: deposit (secure a delivered bag at the drop-off)
--
-- Hands the bag to the mission's own secure logic, exactly as if a player had
-- walked it into the drop volume. Preferred path invokes the zone's ElementCarry
-- directly (deterministic, correct value/multiplier, full peer sync); otherwise
-- the bag is dropped in the volume and the game's own trigger catches it, with a
-- direct secure as a verified fallback. All host-authoritative + auto-synced.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger

-- Identify a bag for a log record. deposit.lua works on bag units rather than
-- jobs, so it resolves the key straight off the unit; guarded because a bag can
-- be destroyed by the securing it is being logged about.
local function bag_ctx(bag)
	local ok, key = pcall(function() return bag:key() end)
	return { bag = ok and key or nil }
end
local util = ALB.util
local A = ALB.assignment

ALB.deposit = ALB.deposit or {}
local D = ALB.deposit

-- Secured once the bag leaves the world or its value is zeroed by the loot mgr.
function D:_is_secured(bag)
	if not util.is_alive(bag) then return true end
	local cd = bag.carry_data and bag:carry_data()
	return cd and cd.value and cd:value() <= 0 and true or false
end

function D:execute(bot, bag, dest)
	if not util.is_alive(bag) then return end
	local cd = bag.carry_data and bag:carry_data()
	if not cd then return end
	-- Record the attempt; a bag that keeps coming back is later left alone.
	local attempts = A:note_deposit(bag:key())
	if attempts > ALB.C.max_deposit_attempts then
		L:warn(L.SUB.jobs, bag_ctx(bag),
			"giving up on an un-securable bag after %d attempt(s)", attempts - 1)
	end
	-- Detach from the bot (restores physics + syncs the unlink).
	if cd.is_linked_to_unit and cd:is_linked_to_unit() then
		util.try(function() cd:unlink() end, "deposit unlink")
	end
	-- Reposition at the drop-off centre (short, vanilla-style + synced) so clients
	-- see it land in the zone and the trigger-catch path lands it inside the volume.
	local drop_pos = dest and (dest.pos or (dest.nav and dest.nav.pos))
	if drop_pos and cd.set_position_and_throw then
		util.try(function()
			cd:set_position_and_throw(drop_pos, Vector3(0, 0, 0), 0)
		end, "deposit reposition")
	end
	-- Preferred: the zone's own securing element. It silently no-ops on a type
	-- filter mismatch, so confirm it actually secured before trusting it.
	if dest and dest.secure_element and dest.secure_element.on_executed then
		util.try(function() dest.secure_element:on_executed(bag) end, "secure via element")
		if self:_is_secured(bag) then
			L:info(L.SUB.jobs, bag_ctx(bag),
				"secured at the %s drop-off", tostring(dest.kind))
			return
		end
	end
	-- Otherwise let the game's own trigger catch the dropped bag; verify shortly
	-- after and secure directly only if it somehow didn't.
	self:_schedule_verify(bag, dest)
end

function D:_schedule_verify(bag, dest)
	if not util.is_alive(bag) then return end
	local id = "AutoLootBots_verify_" .. tostring(bag:key())
	local when = TimerManager:game():time() + ALB.C.deposit_verify_delay
	managers.enemy:add_delayed_clbk(id, function()
		util.try(function() ALB.deposit:_verify(bag, dest) end, "deposit verify")
	end, when)
end

function D:_verify(bag, dest)
	if self:_is_secured(bag) then return end
	local cd = bag.carry_data and bag:carry_data()
	if not cd then return end
	if cd.is_linked_to_unit and cd:is_linked_to_unit() then return end
	L:warn(L.SUB.jobs, bag_ctx(bag),
		"drop-off trigger did not fire; securing directly")
	self:_force_secure(bag, cd)
end

-- Last-resort deterministic secure, mirroring ElementCarry's secure operation.
function D:_force_secure(bag, cd)
	local carry_id = cd:carry_id()
	if not carry_id then return end
	util.try(function()
		if cd.disarm then cd:disarm() end
		local mult = cd.multiplier and cd:multiplier() or nil
		managers.loot:secure(carry_id, mult, false)
		if cd.set_value then cd:set_value(0) end
		if bag:damage() and bag:damage().run_sequence_simple then
			bag:damage():run_sequence_simple("secured")
		end
	end, "force secure")
end
