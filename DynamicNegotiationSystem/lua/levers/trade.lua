-- Dynamic Negotiation System :: L4 -- negotiations continue under fire
--
-- Vanilla switches trading off while the police are actually pushing, and back on
-- once they pull back. With a large hostage pool that is the one place the vanilla
-- model is least believable: a commander with a room full of hostages does not stop
-- talking because the entry team moved.
--
-- THE ENGINE CONTRACT (lib/managers/group_ai_states/groupaistatebesiege.lua)
--
--   _begin_assault_task      assault.active = true, phase = "anticipation"
--                            -- the countdown is NOT touched here; it is still on
--   _upd_assault_task        anticipation -> build: set_trade_countdown(false)   :501
--   ... build / sustain / fade ...
--   assault ends             active = nil, phase = nil, regroup begins           :586
--                            -- the countdown is still off for the whole regroup
--   _end_regroup_task        set_trade_countdown(true)                           :760
--
-- Two consequences drive the whole design below, and the previous version got both
-- of them wrong by treating `assault.active` as a proxy for "vanilla turned trading
-- off":
--
--   1. `active` is true throughout ANTICIPATION, where vanilla still has the
--      countdown ON. Writing false there disables trading vanilla had enabled.
--   2. `active` is nil throughout REGROUP, where vanilla still has the countdown
--      OFF. Writing nothing there leaves the mod's override in place unnoticed.
--
-- So the lever does not model the phase at all. It reads the authoritative value --
-- TradeManager._trade_countdown, the same field that gates the decrement on every
-- peer (trademanager.lua:213) -- and only ever claims when vanilla has already
-- turned trading off. That makes the claim self-evidently a change, which is what
-- keeps the broadcast edge-triggered, and it needs no knowledge of phase names.
--
-- Handing back has two forms, because vanilla has two ways of taking the value
-- back:
--   * release()   from the 1 Hz tick. Vanilla wants the countdown OFF (that is the
--                 only condition under which the claim was ever taken, and the only
--                 vanilla transition back to ON is _end_regroup_task, which has its
--                 own path below). Writes false.
--   * hand_back() from a boundary the mod already hooks -- _end_regroup_task, and
--                 simulation start/end. Vanilla has just set the value itself, so
--                 the claim is dropped and NOTHING is written.
--
-- Why this is network-safe: set_trade_countdown broadcasts itself to peers
-- (TradeManager:set_trade_countdown -> send_to_peers_synched "set_trade_countdown"),
-- and clients decrement their own copy of the custody timer under the same flag, so
-- driving it host-side keeps every peer in step. respawn_penalty is never written,
-- because clients tick that value themselves and a host-side change would desync
-- every custody timer on screen.

local DNS = _G.DynamicNegotiation
local U = DNS.util
local S = DNS.session

local TR = {}
DNS.lever_trade = TR

TR.OVERRIDE = "trade"

local function set_countdown(trade_manager, enabled)
	if type(trade_manager) ~= "table" then return false end
	if type(trade_manager.set_trade_countdown) ~= "function" then return false end
	local ok = U.try(trade_manager.set_trade_countdown, trade_manager, enabled)
	if not ok then
		DNS.log:warn("could not set the trade countdown")
		return false
	end
	return true
end

-- True only when vanilla has positively turned the countdown off. A missing field
-- (a game build that renamed it, another mod replacing TradeManager) reads as "not
-- off", so the lever declines to act rather than guessing.
function TR.vanilla_countdown_off(trade_manager)
	return U.get(trade_manager, "_trade_countdown") == false
end

-- Reconcile the countdown with what policy wants. Returns true when an actual state
-- change happened. `assault_active` means "the assault this claim covers is still
-- running" -- it is a scope test, not a proxy for the countdown state.
function TR.evaluate(trade_manager, engage, assault_active)
	if S.is_owned(TR.OVERRIDE) then
		-- Hold only while the assault is still running AND leverage still justifies
		-- it. Anything else hands the value back to vanilla's off state.
		if engage and assault_active then return false end
		return TR.release(trade_manager)
	end

	if not engage or not assault_active then return false end

	-- Nothing to do while vanilla is already counting down (the whole anticipation
	-- phase). Claiming here would take ownership of a value the mod never changed.
	if not TR.vanilla_countdown_off(trade_manager) then return false end

	if not set_countdown(trade_manager, true) then return false end

	-- The claim is only taken once the engine call succeeded. Claiming a failed
	-- override would leave the lever believing it owns something it never set, and
	-- block every later attempt.
	S.own(TR.OVERRIDE, true)
	DNS.log:debug("negotiations continue under fire: trade countdown held on")
	return true
end

-- Hand the value back to the off state vanilla is still in. Used by the tick path.
function TR.release(trade_manager)
	if not S.is_owned(TR.OVERRIDE) then return false end
	S.release(TR.OVERRIDE)
	set_countdown(trade_manager, false)
	DNS.log:debug("trade countdown handed back to vanilla")
	return true
end

-- Drop the claim without writing, for the boundaries where vanilla has just set the
-- value itself: _end_regroup_task turns the countdown back on, and simulation
-- start/end tear the whole session down. Writing here would override vanilla in the
-- one direction this mod exists to avoid.
function TR.hand_back()
	if not S.is_owned(TR.OVERRIDE) then return false end
	S.release(TR.OVERRIDE)
	DNS.log:debug("trade countdown claim dropped at a vanilla boundary")
	return true
end
