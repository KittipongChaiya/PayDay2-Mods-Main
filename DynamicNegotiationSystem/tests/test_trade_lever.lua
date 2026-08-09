-- Dynamic Negotiation System :: unit tests for levers/trade.lua
--
-- The trade lever is the only thing the mod does that reaches clients, and it does
-- so through one vanilla call -- TradeManager:set_trade_countdown, which broadcasts
-- itself to peers. Three properties therefore matter more than anything else:
--
--   * it is EDGE TRIGGERED. A steady state must produce zero engine calls, because
--     every call is a network broadcast.
--   * it only ever claims a countdown VANILLA HAS ALREADY TURNED OFF. Anything else
--     means switching trading off in a phase where vanilla had it on.
--   * it always hands control back. Whatever happens, the mod must not leave the
--     countdown in a state vanilla did not choose.
--
-- The fixtures below mirror the real phase timeline in
-- lib/managers/group_ai_states/groupaistatebesiege.lua:
--
--   anticipation   assault.active = true,  countdown still TRUE   (:414, :501)
--   build/sustain  assault.active = true,  countdown FALSE        (:501)
--   regroup        assault.active = nil,   countdown still FALSE  (:586)
--   regroup end    vanilla sets countdown TRUE itself             (:760)

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")
mock.load("levers/trade.lua")

local DNS = _G.DynamicNegotiation
local TR = DNS.lever_trade
local S = DNS.session

-- The police are pushing: vanilla turned the countdown off at anticipation->build.
local function pushing()
	S.reset()
	return mock.trade_manager { trade_countdown = false }
end

-- The stand-off before the assault: assault.active is already true, but vanilla has
-- NOT turned the countdown off yet.
local function anticipating()
	S.reset()
	return mock.trade_manager { trade_countdown = true }
end

T.test("engaging while the police push turns the countdown on exactly once", function()
	local tm = pushing()
	T.truthy(TR.evaluate(tm, true, true))
	T.eq(#tm.countdown_calls, 1)
	T.eq(tm.countdown_calls[1], true)
	T.truthy(S.is_owned("trade"))
end)

T.test("a steady engaged state produces no further engine calls", function()
	local tm = pushing()
	TR.evaluate(tm, true, true)
	for _ = 1, 50 do TR.evaluate(tm, true, true) end
	T.eq(#tm.countdown_calls, 1, "every extra call would be a redundant network broadcast")
end)

T.test("a steady disengaged state never touches the countdown at all", function()
	local tm = pushing()
	for _ = 1, 50 do TR.evaluate(tm, false, true) end
	T.eq(#tm.countdown_calls, 0)
	T.falsy(S.is_owned("trade"))
end)

T.test("during anticipation the lever does not engage -- vanilla is still counting down", function()
	-- assault.active is true here, so a lever keyed on that flag alone would claim.
	-- Vanilla has the countdown ON for the whole anticipation phase; claiming it
	-- would mean a later release writes `false` and disables trading vanilla had
	-- enabled -- the mod shortening the negotiation it exists to lengthen.
	local tm = anticipating()
	T.falsy(TR.evaluate(tm, true, true))
	T.eq(#tm.countdown_calls, 0, "no broadcast for a value that is already what we want")
	T.falsy(S.is_owned("trade"))
end)

T.test("losing leverage while the police push restores vanilla's countdown-off state", function()
	local tm = pushing()
	TR.evaluate(tm, true, true)
	T.truthy(TR.evaluate(tm, false, true))
	T.eq(#tm.countdown_calls, 2)
	T.eq(tm.countdown_calls[2], false, "mid-assault, vanilla's state is countdown-off")
	T.falsy(S.is_owned("trade"))
end)

T.test("when the assault ends the claim is restored, because regroup is still countdown-off", function()
	-- _end_regroup_task runs at the END of regroup, not the start: for the whole
	-- regroup window vanilla still has the countdown off. Dropping the claim without
	-- writing here would leave the mod's override in place, unnoticed, for tens of
	-- seconds -- and selftest could not see it, because nothing is owned any more.
	local tm = pushing()
	TR.evaluate(tm, true, true)

	T.truthy(TR.evaluate(tm, true, false))
	T.eq(#tm.countdown_calls, 2)
	T.eq(tm.countdown_calls[2], false, "regroup is a countdown-off window in vanilla")
	T.falsy(S.is_owned("trade"))
end)

T.test("engaging outside an assault is a no-op", function()
	local tm = pushing()
	T.falsy(TR.evaluate(tm, true, false))
	T.eq(#tm.countdown_calls, 0)
	T.falsy(S.is_owned("trade"))
end)

T.test("the lever can re-engage on a later assault after releasing", function()
	local tm = pushing()
	TR.evaluate(tm, true, true)
	TR.evaluate(tm, true, false)
	T.falsy(S.is_owned("trade"))

	T.truthy(TR.evaluate(tm, true, true))
	T.truthy(S.is_owned("trade"))
	T.eq(#tm.countdown_calls, 3)
	T.eq(tm.countdown_calls[3], true)
end)

T.test("hand_back drops the claim without writing anything", function()
	-- Used only from boundaries where vanilla has just set the value itself:
	-- _end_regroup_task turns the countdown back on, so writing here would override
	-- vanilla in the one direction this mod exists to avoid.
	local tm = pushing()
	TR.evaluate(tm, true, true)
	local before = #tm.countdown_calls

	T.truthy(TR.hand_back())
	T.eq(#tm.countdown_calls, before, "no engine call at a vanilla boundary")
	T.falsy(S.is_owned("trade"))
end)

T.test("hand_back with nothing owned is a safe no-op", function()
	pushing()
	T.falsy(TR.hand_back())
end)

T.test("release with nothing owned is a safe no-op", function()
	local tm = pushing()
	T.falsy(TR.release(tm))
	T.falsy(TR.release(nil))
	T.eq(#tm.countdown_calls, 0)
end)

T.test("a missing trade manager is refused without throwing and claims nothing", function()
	pushing()
	T.falsy(TR.evaluate(nil, true, true))
	T.falsy(TR.evaluate({}, true, true))
	T.falsy(S.is_owned("trade"))
end)

T.test("a trade manager with no countdown field is declined rather than guessed at", function()
	-- A game build that renamed the field, or another mod replacing TradeManager:
	-- without a positive "vanilla turned this off" the lever must not act.
	S.reset()
	local tm = { set_trade_countdown = function() end }
	T.falsy(TR.vanilla_countdown_off(tm))
	T.falsy(TR.evaluate(tm, true, true))
	T.falsy(S.is_owned("trade"))
end)

T.test("a trade manager whose countdown setter throws does not leave a false claim", function()
	S.reset()
	local tm = { _trade_countdown = false, set_trade_countdown = function() error("network down") end }
	T.falsy(TR.evaluate(tm, true, true))
	T.falsy(S.is_owned("trade"),
		"claiming an override we failed to install would block every later attempt")
end)
