-- Dynamic Negotiation System :: the fallback-to-vanilla matrix
--
-- The mod's central promise: whenever negotiation is not possible, the game must
-- behave EXACTLY as it does without the mod installed. Each condition below is
-- checked the same way -- set it, then assert that all four lever outputs are the
-- vanilla identity and that no engine value was written.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")
mock.load("negotiation/weights.lua")
mock.load("negotiation/value.lua")
mock.load("negotiation/policy.lua")
mock.load("runtime/snapshot.lua")
mock.load("levers/anticipation.lua")
mock.load("levers/force.lua")
mock.load("levers/control_window.lua")
mock.load("levers/trade.lua")
mock.load("runtime/controller.lua")

local DNS = _G.DynamicNegotiation
local CT = DNS.controller

-- Enough hostages that the mod would definitely act, if it were allowed to.
local LOUD_AND_HELD = { hostages = 12, police_hostages = 3 }

local function arrange(state_opts, env_opts)
	env_opts = env_opts or {}
	DNS.config.reset()
	DNS.session.reset()
	CT.reset()

	local state = mock.group_ai_state(state_opts)
	_G.Network = { is_server = function() return env_opts.is_server ~= false end }
	_G.managers = {
		groupai = { state = function() return state end },
		trade = mock.trade_manager { queue = { { id = "a" } } },
		skirmish = { is_skirmish = function() return env_opts.skirmish or false end },
	}
	return state
end

local function assert_vanilla(label)
	local d = CT.decide()
	T.eq(d.anticipation_bonus_s, 0, label .. ": added anticipation time")
	T.eq(d.control_bonus_s, 0, label .. ": added control time")
	T.eq(d.force_mul, 1, label .. ": softened the assault force")
	T.falsy(d.trade_engage, label .. ": held the trade countdown")
end

-- The control case: with none of the conditions applying, the mod DOES act.
-- Without this the whole file could pass by the mod simply never doing anything.
T.test("control case: with hostages held and nothing blocking, the mod acts", function()
	arrange(LOUD_AND_HELD)
	local d = CT.decide()
	T.lt(0, d.anticipation_bonus_s)
	T.lt(0, d.control_bonus_s)
	T.lt(d.force_mul, 1)
end)

T.test("falls back to vanilla when the master switch is off", function()
	arrange(LOUD_AND_HELD)
	DNS.config.set("enabled", false)
	assert_vanilla("disabled")
end)

T.test("falls back to vanilla on a client -- the host owns the assault cycle", function()
	arrange(LOUD_AND_HELD, { is_server = false })
	assert_vanilla("client")
end)

T.test("falls back to vanilla in stealth -- there is no negotiation before the alarm", function()
	arrange({ hostages = 12, police_hostages = 3, whisper_mode = true })
	assert_vanilla("stealth")
end)

T.test("falls back to vanilla in hunt mode -- the police have stopped talking", function()
	arrange({ hostages = 12, police_hostages = 3, hunt_mode = true })
	assert_vanilla("hunt")
end)

T.test("falls back to vanilla when a mission script owns the assault cycle", function()
	arrange({ hostages = 12, police_hostages = 3, assault_disabled = true })
	assert_vanilla("mission-scripted")
end)

T.test("falls back to vanilla in skirmish, which drives its own waves", function()
	arrange(LOUD_AND_HELD, { skirmish = true })
	assert_vanilla("skirmish")
end)

T.test("falls back to vanilla with no hostages and nobody converted", function()
	arrange { hostages = 0 }
	assert_vanilla("no hostages")
end)

T.test("falls back to vanilla when the group AI state is unrecognised", function()
	local state = arrange(LOUD_AND_HELD)
	state.hostage_count = nil
	assert_vanilla("unknown group AI state")
end)

T.test("falls back to vanilla when there is no group AI manager at all", function()
	arrange(LOUD_AND_HELD)
	_G.managers = {}
	assert_vanilla("no managers")
end)

T.test("falls back to vanilla when every engine accessor throws", function()
	arrange(LOUD_AND_HELD)
	local hostile = setmetatable({}, { __index = function() error("engine said no") end })
	_G.managers = { groupai = { state = function() return hostile end } }
	assert_vanilla("hostile engine")
end)

T.test("falls back to vanilla once the per-heist time budget is exhausted", function()
	arrange(LOUD_AND_HELD)
	DNS.session.add_extra(DNS.config.get("max_total_extra_s"))
	local d = CT.decide()
	T.eq(d.anticipation_bonus_s, 0)
	T.eq(d.control_bonus_s, 0)
end)

--============================================================================
-- applying an identity decision must not write anything
--============================================================================

T.test("a vanilla decision leaves every engine value byte-identical", function()
	local state = arrange({ hostages = 12, police_hostages = 3, whisper_mode = true })
	state._task_data.assault.next_dispatch_t = 500
	state._task_data.assault.force = 16
	local pristine = state._tweak_data.assault.hostage_hesitation_delay
	local pristine_copy = DNS.util.copy_array(pristine)

	CT.on_assault_begin_pre(state)
	CT.on_assault_begin_post(state)
	CT.on_regroup_end(state)

	T.eq(state._tweak_data.assault.hostage_hesitation_delay, pristine,
		"the hesitation table must be the same object")
	T.arrays_equal(pristine, pristine_copy, "with the same values")
	T.eq(state._task_data.assault.next_dispatch_t, 500)
	T.eq(state._task_data.assault.force, 16)
	T.eq(DNS.session.total_extra_s, 0, "nothing may be charged to the budget")
end)

T.test("disabling the mod mid-heist releases every override it was holding", function()
	local state = arrange(LOUD_AND_HELD)
	CT.on_assault_begin_pre(state)
	T.truthy(DNS.session.is_owned("hesitation"))

	DNS.config.set("enabled", false)
	CT.on_assault_begin_post(state)
	T.falsy(DNS.session.is_owned("hesitation"),
		"a mod switched off between the pre and post hook must still put things back")
end)
