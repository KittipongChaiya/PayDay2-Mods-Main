-- Dynamic Negotiation System :: orchestration
--
-- Ties the pure decision core to the levers. Every hook body in runtime/hooks.lua
-- is a one-line call into this module, so the logic is testable without a hook
-- system and the hook file stays a plain wiring list.
--
-- There is no tick. decide() is called only at the vanilla boundaries the mod
-- already hooks -- assault start, regroup end -- plus a one-per-second gate on the
-- trade path, which piggy-backs on an update vanilla is running anyway. Nothing
-- here polls, and nothing is cached: an evaluation is a handful of table reads and
-- some arithmetic, and a cache would only add a way for the answer to go stale.

local DNS = _G.DynamicNegotiation
local U = DNS.util
local S = DNS.session

local CT = {}
DNS.controller = CT

-- Seconds between trade-lever evaluations on the per-frame trade update.
CT.TRADE_INTERVAL = 1.0

function CT.reset()
	CT.registry = {}
	CT._trade_t = nil
	CT._pending = nil
	CT._pending_anticipation = nil
	return CT
end

function CT.now()
	local timer = rawget(_G, "TimerManager")
	if not timer then return 0 end
	local ok, t = U.try(function() return TimerManager:game():time() end)
	return (ok and U.is_finite(t)) and t or 0
end

local function group_ai_state()
	local managers = rawget(_G, "managers")
	local groupai = managers and managers.groupai
	if not groupai then return nil end
	return U.call(groupai, "state")
end

local function trade_manager()
	local managers = rawget(_G, "managers")
	return managers and managers.trade or nil
end

-- Mirrors snapshot.env's host test, so the early-out on the trade path and the
-- inert-snapshot rule can never disagree about which peer this is.
function CT.is_host()
	local network = rawget(_G, "Network")
	return (network and U.call(network, "is_server")) and true or false
end

-- Whether negotiation is possible at all right now. Every condition here is a
-- documented fallback: when any of them holds, the mod produces the vanilla
-- identity and touches nothing.
function CT.active(snapshot, cfg)
	if type(cfg) ~= "table" or not cfg.enabled then return false end
	if type(snapshot) ~= "table" then return false end
	if snapshot.inert then return false end          -- client, skirmish, or an unknown GroupAI state
	if snapshot.whisper then return false end        -- stealth: nobody is negotiating yet
	if snapshot.hunt then return false end           -- hunt mode: the police have stopped talking
	if snapshot.assault_disabled then return false end -- a mission script owns the assault cycle
	return true
end

-- The current decision, plus the snapshot it came from. This is the single entry
-- point every lever call goes through, so the fallback matrix is enforced in one
-- place rather than repeated at each hook.
function CT.decide()
	local cfg = DNS.config.snapshot()
	local snapshot = DNS.snapshot.build(DNS.snapshot.env(CT.registry, S.spent(CT.now(), cfg)))

	if not CT.active(snapshot, cfg) then
		return DNS.policy.identity(), snapshot, cfg
	end

	local leverage = DNS.value.evaluate(snapshot, cfg)
	return DNS.policy.decide(leverage, S.view(), cfg), snapshot, cfg
end

--============================================================================
-- assault-cycle boundaries
--============================================================================

-- Before vanilla computes the assault's anticipation phase: make the hesitation
-- delay longer so vanilla derives phase_end_t, the VO delay and the HUD countdown
-- from the extended value in one consistent pass.
--
-- The swap is skipped entirely with no hostages held, because vanilla reads the
-- hesitation leaf only inside `if self._hostage_headcount > 0` (groupaistatebesiege
-- .lua:430). Applying it there would change nothing and still charge the per-heist
-- budget: leverage can be non-zero from converted cops alone, so the mod would spend
-- its ceiling buying delay the engine never asked for.
function CT.on_assault_begin_pre(state)
	local decision = CT.decide()
	CT._pending = decision
	CT._pending_anticipation = nil

	if U.num(U.get(state, "_hostage_headcount"), 0) <= 0 then return end

	if DNS.lever_anticipation.apply(state, decision.anticipation_bonus_s) then
		CT._pending_anticipation = decision.anticipation_bonus_s
	end
end

-- Immediately after: put the vanilla table back, charge whatever time was actually
-- added to the per-heist budget, and soften the committed force.
function CT.on_assault_begin_post(state)
	if DNS.lever_anticipation.restore() then
		S.add_extra(CT._pending_anticipation)
	end
	CT._pending_anticipation = nil

	-- The pre-hook's decision is reused so both halves of the bracket describe the
	-- same assault; if it never ran, decide fresh rather than skipping the lever.
	local decision = CT._pending or CT.decide()
	CT._pending = nil

	DNS.lever_force.apply(U.get(state, "_task_data", "assault"), decision.force_mul)
end

-- The assault is over and vanilla has just scheduled the next one. Hand back any
-- override still held, then extend the negotiation window.
function CT.on_regroup_end(state)
	-- A safety boundary for the bracket: if the engine threw inside
	-- _begin_assault_task, this is where the leak is recovered.
	DNS.lever_anticipation.restore()
	-- Vanilla has just called set_trade_countdown(true) itself, so the claim is
	-- dropped without writing anything.
	DNS.lever_trade.hand_back()

	local decision = CT.decide()
	S.add_extra(DNS.lever_control_window.apply(U.get(state, "_task_data"), decision.control_bonus_s))
end

--============================================================================
-- inputs
--============================================================================

-- Resolve a hostage's unit type from its engine key, so the weighting can tell a
-- cuffed officer from a special. Best effort: an unresolvable key simply carries no
-- unit type and is weighted as an ordinary hostage.
local function resolve_unit_type(state, key)
	local record = U.get(state, "_police", key)
	local unit = record and record.unit
	if not unit then return nil end
	local base = U.call(unit, "base")
	local tweak = base and rawget(base, "_tweak_table")
	return type(tweak) == "string" and tweak or nil
end

-- GroupAIStateBase:on_hostage_state(state, key, police, skip_announcement) is the
-- one boundary through which every hostage gain and loss passes.
function CT.on_hostage_state(group_ai_state_obj, held, key, police)
	if key == nil then return end
	CT.registry = CT.registry or {}

	if held then
		CT.registry[key] = {
			police = police and true or false,
			tweak = police and resolve_unit_type(group_ai_state_obj, key) or nil,
		}
	else
		CT.registry[key] = nil
	end
end

-- A trade is starting: leverage has been spent and must recover before it counts
-- again. Without this a crew could trade repeatedly at no cost to their standing.
--
-- This runs as a PRE hook on TradeManager:on_hostage_traded and repeats vanilla's
-- own guard, because vanilla returns without trading when a respawn callback is
-- already pending or a trade is in progress (trademanager.lua:943-945) and a
-- PostHook cannot see that early return. The caller fires once per hostage on trade
-- animation completion, so without this test a second hostage arriving during the
-- 2-second Respawn_criminal_on_trade window charges leverage for a trade that never
-- happened -- three calls could zero leverage having freed one criminal.
function CT.on_trade_starting(tm)
	if U.get(tm, "_criminal_respawn_clbk") or U.get(tm, "_trade_in_progress") then
		return false
	end

	local cfg = DNS.config.snapshot()
	S.add_spend(cfg.spend_per_trade, CT.now(), cfg)
	return true
end

--============================================================================
-- the trade lever's gate
--============================================================================

-- Called from vanilla's per-frame TradeManager:update. Everything expensive sits
-- behind a one-per-second gate; the common path is two comparisons.
function CT.tick_trade(t)
	local now = U.is_finite(t) and t or CT.now()
	local last = CT._trade_t
	if last and now >= last and now - last < CT.TRADE_INTERVAL then return end
	CT._trade_t = now

	-- Clients cannot drive this. The host is authoritative for GroupAI and owns the
	-- set_trade_countdown broadcast, and a client's decision pass is built only to be
	-- thrown away (snapshot.build returns inert on is_host == false). Bailing here
	-- keeps the mod's only per-frame hook free of work on every non-host peer.
	if not CT.is_host() then return end

	local decision = CT.decide()
	local state = group_ai_state()
	local assault_active = U.get(state, "_task_data", "assault", "active") and true or false

	DNS.lever_trade.evaluate(trade_manager(), decision.trade_engage, assault_active)
end

--============================================================================
-- heist lifecycle
--============================================================================

-- Hand back every override the mod might still be holding.
--
-- BOTH lifecycle boundaries must go through this, and the order matters: S.reset()
-- discards the ownership records, so an override not restored before it can never be
-- restored afterwards. The hesitation leaf is installed on the SHARED global
-- tweak_data.group_ai table (GroupAIStateBesiege:init assigns, not copies -- see
-- groupaistatebesiege.lua:12), so a leak there outlives the heist, outlives the mod
-- being switched off, and compounds by the bonus again on every subsequent assault.
-- on_simulation_started previously reset without restoring, which is exactly that.
local function release_all_overrides()
	DNS.lever_anticipation.restore()
	DNS.lever_trade.hand_back()
end

function CT.on_simulation_started()
	release_all_overrides()
	CT.reset()
	S.reset()

	-- Crime Spree stacks its own escalation modifiers on top of the assault cycle,
	-- so the mod applies a lighter touch there rather than compounding with them.
	local managers = rawget(_G, "managers")
	local spree = managers and managers.crime_spree
	if spree and U.call(spree, "is_active") then
		S.scale = U.clamp(DNS.config.get("crime_spree_scale"), 0, 1)
	end

	DNS.log:info("session ready (scale %.2f)", S.scale)
end

function CT.on_simulation_ended()
	release_all_overrides()
	CT.reset()
	S.reset()
end

CT.reset()
