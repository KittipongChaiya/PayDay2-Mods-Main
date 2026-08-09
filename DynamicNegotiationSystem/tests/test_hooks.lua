-- Dynamic Negotiation System :: unit tests for runtime/hooks.lua and runtime/controller.lua
--
-- Installation must be feature-detected and idempotent, and every hook body must
-- survive a throwing callee: these bodies run inside engine code, so an error
-- escaping one of them is a crash in the middle of the assault cycle.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")
mock.load("core/capabilities.lua")
mock.load("negotiation/weights.lua")
mock.load("negotiation/value.lua")
mock.load("negotiation/policy.lua")
mock.load("runtime/snapshot.lua")
mock.load("levers/anticipation.lua")
mock.load("levers/force.lua")
mock.load("levers/control_window.lua")
mock.load("levers/trade.lua")
mock.load("runtime/controller.lua")
mock.load("runtime/hooks.lua")

local DNS = _G.DynamicNegotiation
local H = DNS.hooks
local CT = DNS.controller

local function game(opts)
	opts = opts or {}
	local state = mock.group_ai_state(opts.state_opts or { hostages = 6 })
	local trade = mock.trade_manager(opts.trade_opts or {})
	local hooks = mock.make_hooks()

	local g = {
		Hooks = hooks,
		Network = { is_server = function() return true end },
		GroupAIStateBase = {
			on_hostage_state = function() end,
			on_simulation_started = function() end,
			on_simulation_ended = function() end,
		},
		GroupAIStateBesiege = {
			_begin_assault_task = function() end,
			_end_regroup_task = function() end,
		},
		TradeManager = {
			update = function() end,
			set_trade_countdown = function() end,
			on_hostage_traded = function() end,
		},
	}

	_G.managers = {
		groupai = { state = function() return state end },
		trade = trade,
	}
	DNS.config.reset()
	DNS.session.reset()
	CT.reset()
	H._installed = false

	return g, state, trade, hooks
end

T.test("a complete game surface installs every hook", function()
	local g, _, _, hooks = game()
	T.truthy(H.install(g))
	for _, id in ipairs(H.IDS) do
		T.truthy(hooks.installed(id), "missing hook: " .. id)
	end
end)

T.test("installation is idempotent -- a second call adds nothing", function()
	local g, _, _, hooks = game()
	H.install(g)
	local n = hooks.count()
	T.falsy(H.install(g))
	T.eq(hooks.count(), n)
end)

T.test("a missing class is skipped rather than fatal", function()
	local g, _, _, hooks = game()
	g.TradeManager = nil
	T.truthy(H.install(g), "the assault levers are still worth installing")
	T.falsy(hooks.installed("DNS_TradeUpdate"))
	T.truthy(hooks.installed("DNS_BeginAssaultPre"))
end)

T.test("a missing method is skipped rather than fatal", function()
	local g, _, _, hooks = game()
	g.GroupAIStateBesiege._end_regroup_task = nil
	T.truthy(H.install(g))
	T.falsy(hooks.installed("DNS_EndRegroupPost"))
	T.truthy(hooks.installed("DNS_BeginAssaultPre"))
end)

T.test("with no hook system at all, nothing is installed and nothing throws", function()
	local g = game()
	g.Hooks = nil
	T.falsy(H.install(g))
end)

T.test("with no usable lever the mod declines to install", function()
	local g, _, _, hooks = game()
	g.GroupAIStateBesiege = nil
	T.falsy(H.install(g))
	T.eq(hooks.count(), 0, "a mod with no levers must not leave hooks behind")
end)

--============================================================================
-- hook bodies
--============================================================================

T.test("the assault-start bracket extends hesitation and puts it back", function()
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)

	local pristine = state._tweak_data.assault.hostage_hesitation_delay
	hooks.call("DNS_BeginAssaultPre", state)
	T.neq(state._tweak_data.assault.hostage_hesitation_delay, pristine, "hesitation should be extended")
	T.lt(pristine[1], state._tweak_data.assault.hostage_hesitation_delay[1])

	hooks.call("DNS_BeginAssaultPost", state)
	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine, "and restored afterwards")
end)

T.test("the assault-start bracket charges the time it added to the per-heist budget", function()
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	T.eq(DNS.session.total_extra_s, 0)
	hooks.call("DNS_BeginAssaultPre", state)
	hooks.call("DNS_BeginAssaultPost", state)
	T.lt(0, DNS.session.total_extra_s)
end)

T.test("the assault-start post hook softens the committed force", function()
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	state._task_data.assault.force = 16
	hooks.call("DNS_BeginAssaultPre", state)
	hooks.call("DNS_BeginAssaultPost", state)
	T.lt(state._task_data.assault.force, 16)
end)

T.test("the regroup-end hook pushes the next assault further out", function()
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	state._task_data.assault.next_dispatch_t = 500
	hooks.call("DNS_EndRegroupPost", state)
	T.lt(500, state._task_data.assault.next_dispatch_t)
end)

T.test("the regroup-end hook also recovers a leaked hesitation override", function()
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	local pristine = state._tweak_data.assault.hostage_hesitation_delay
	hooks.call("DNS_BeginAssaultPre", state)
	-- vanilla throws; the post hook never runs
	hooks.call("DNS_EndRegroupPost", state)
	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine)
end)

T.test("the hostage hook maintains the registry in both directions", function()
	local g, state, _, hooks = game()
	H.install(g)
	hooks.call("DNS_HostageState", state, true, "key_a", true)
	T.truthy(CT.registry.key_a)
	T.truthy(CT.registry.key_a.police)

	hooks.call("DNS_HostageState", state, false, "key_a", true)
	T.eq(CT.registry.key_a, nil)
end)

T.test("simulation start clears session state left over from the previous heist", function()
	local g, state, _, hooks = game()
	H.install(g)
	DNS.session.add_extra(120)
	CT.registry.stale = { police = true }

	hooks.call("DNS_SimStarted", state)
	T.eq(DNS.session.total_extra_s, 0)
	T.eq(CT.registry.stale, nil)
end)

T.test("simulation START restores an override held over from a previous heist", function()
	-- The hesitation leaf is installed on the SHARED global tweak_data.group_ai table
	-- (GroupAIStateBesiege:init assigns it, it does not copy -- groupaistatebesiege
	-- .lua:12). A heist boundary reached with the override still held -- host
	-- migration, an abrupt level swap, an engine raise inside the assault bracket --
	-- used to reset the ownership record WITHOUT restoring first. The extended array
	-- then stayed installed for the rest of the process, was re-read as if it were
	-- pristine, and drifted further on every later assault -- surviving even the mod
	-- being switched off. on_simulation_ended restored first; this one did not.
	local g, state, _, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	local pristine = state._tweak_data.assault.hostage_hesitation_delay
	local pristine_copy = DNS.util.copy_array(pristine)

	hooks.call("DNS_BeginAssaultPre", state)
	T.truthy(DNS.session.is_owned("hesitation"), "arrange: the bracket is open")
	T.neq(state._tweak_data.assault.hostage_hesitation_delay, pristine,
		"arrange: an extended array is installed")

	hooks.call("DNS_SimStarted")

	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine,
		"the pristine table object must be back in place")
	T.arrays_equal(state._tweak_data.assault.hostage_hesitation_delay, pristine_copy,
		"with vanilla's values, not the extended ones")
	T.falsy(DNS.session.is_owned("hesitation"))
end)

T.test("with no hostages the hesitation swap is skipped and the budget is untouched", function()
	-- Vanilla reads hostage_hesitation_delay only inside `if _hostage_headcount > 0`
	-- (groupaistatebesiege.lua:430). Leverage can still be non-zero from converted
	-- cops alone, so applying the swap here would change nothing the engine reads and
	-- still charge the per-heist ceiling for delay that was never bought.
	local g, state, _, hooks = game { state_opts = { hostages = 0 } }
	H.install(g)
	state._converted = { a = {}, b = {}, c = {}, d = {} }
	local pristine = state._tweak_data.assault.hostage_hesitation_delay

	hooks.call("DNS_BeginAssaultPre", state)
	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine,
		"nothing may be installed where vanilla will not read it")
	T.falsy(DNS.session.is_owned("hesitation"))

	hooks.call("DNS_BeginAssaultPost", state)
	T.eq(DNS.session.total_extra_s, 0, "and nothing may be charged to the budget")
end)

T.test("a trade vanilla will refuse costs no leverage", function()
	-- TradeManager:on_hostage_traded returns without trading when a respawn callback
	-- is already pending or a trade is in progress (trademanager.lua:943-945), and
	-- coplogictrade fires it once per hostage on animation completion. Charging on
	-- those calls could zero leverage for a full recovery window having actually
	-- freed one criminal. A PostHook cannot see the early return; this hook is PRE.
	local g, _, trade, hooks = game()
	H.install(g)
	mock.set_time(0)
	local cfg = DNS.config.snapshot()

	hooks.call("DNS_HostageTraded", trade)
	local after_real = DNS.session.spent(0, cfg)
	T.lt(0, after_real, "a real trade must cost leverage")

	trade._trade_in_progress = true
	hooks.call("DNS_HostageTraded", trade)
	T.near(DNS.session.spent(0, cfg), after_real, 1e-9,
		"a call vanilla early-returns from must cost nothing")

	trade._trade_in_progress = nil
	trade._criminal_respawn_clbk = "Respawn_criminal_on_trade"
	hooks.call("DNS_HostageTraded", trade)
	T.near(DNS.session.spent(0, cfg), after_real, 1e-9,
		"nor may a second hostage arriving inside the respawn window")
end)

T.test("simulation end restores every override the mod still holds", function()
	local g, state, trade, hooks = game { state_opts = { hostages = 8 } }
	H.install(g)
	local pristine = state._tweak_data.assault.hostage_hesitation_delay
	hooks.call("DNS_BeginAssaultPre", state)
	DNS.session.own("trade", true)

	hooks.call("DNS_SimEnded", state)
	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine)
	T.falsy(DNS.session.is_owned("trade"))
	T.falsy(DNS.session.is_owned("hesitation"))
end)

T.test("a completed trade spends leverage", function()
	local g, _, trade, hooks = game()
	H.install(g)
	T.eq(DNS.session.spent(0, DNS.config.snapshot()), 0)
	hooks.call("DNS_HostageTraded", trade)
	T.lt(0, DNS.session.spent(mock.time(), DNS.config.snapshot()))
end)

T.test("the per-frame trade hook is gated -- it does not evaluate on every call", function()
	local g, state, trade, hooks = game { state_opts = { hostages = 12 } }
	H.install(g)
	state._task_data.assault.active = true
	mock.set_time(0)

	local evaluations = 0
	local real_decide = CT.decide
	CT.decide = function(...) evaluations = evaluations + 1 return real_decide(...) end

	for _ = 1, 120 do hooks.call("DNS_TradeUpdate", trade, 0, 1 / 60) end
	CT.decide = real_decide

	T.lte(evaluations, 2, "a frame-rate evaluation would defeat the whole no-polling design")
end)

T.test("the trade hook engages the countdown once leverage is high during an assault", function()
	-- trade_countdown = false is the build/sustain state: vanilla has turned trading
	-- off, which is the only condition under which this lever acts.
	local g, state, trade, hooks = game {
		state_opts = { hostages = 12 },
		trade_opts = { trade_countdown = false },
	}
	H.install(g)
	state._task_data.assault.active = true

	mock.set_time(100)
	hooks.call("DNS_TradeUpdate", trade, 100, 0.016)
	T.eq(#trade.countdown_calls, 1)
	T.eq(trade.countdown_calls[1], true)
end)

T.test("the trade hook stays silent through anticipation, where vanilla still trades", function()
	-- assault.active is already true during anticipation but vanilla has NOT turned
	-- the countdown off yet (groupaistatebesiege.lua:414 vs :501). The mod must not
	-- claim a value it did not change.
	local g, state, trade, hooks = game {
		state_opts = { hostages = 12 },
		trade_opts = { trade_countdown = true },
	}
	H.install(g)
	state._task_data.assault.active = true

	mock.set_time(100)
	hooks.call("DNS_TradeUpdate", trade, 100, 0.016)
	T.eq(#trade.countdown_calls, 0)
	T.falsy(DNS.session.is_owned("trade"))
end)

--============================================================================
-- every hook body must survive a broken world
--============================================================================

T.test("no hook body throws when the engine hands it nothing", function()
	local g, _, _, hooks = game()
	H.install(g)
	for _, id in ipairs(H.IDS) do
		if hooks.installed(id) then
			local ok = pcall(hooks.call, id, nil)
			T.truthy(ok, id .. " threw on a nil argument")
		end
	end
end)

T.test("no hook body throws when the managers table has gone away", function()
	local g, state, _, hooks = game()
	H.install(g)
	_G.managers = {}
	for _, id in ipairs(H.IDS) do
		if hooks.installed(id) then
			local ok = pcall(hooks.call, id, state, true, "k", false)
			T.truthy(ok, id .. " threw with no managers")
		end
	end
end)

T.test("no hook body throws when every engine accessor raises", function()
	local g, _, _, hooks = game()
	H.install(g)
	local hostile = setmetatable({}, { __index = function() error("engine said no") end })
	_G.managers = { groupai = { state = function() return hostile end }, trade = hostile }
	for _, id in ipairs(H.IDS) do
		if hooks.installed(id) then
			local ok = pcall(hooks.call, id, hostile, true, "k", false)
			T.truthy(ok, id .. " threw against a hostile engine")
		end
	end
end)
