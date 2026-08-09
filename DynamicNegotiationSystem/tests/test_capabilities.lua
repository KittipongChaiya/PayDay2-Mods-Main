-- Dynamic Negotiation System :: unit tests for core/capabilities.lua
--
-- The mod must survive a game build, or another mod, that does not present the
-- methods it hooks. The rule under test: a missing capability disables exactly the
-- lever that needed it and nothing else -- never a crash, never a silent
-- half-installed state.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("core/capabilities.lua")

local DNS = _G.DynamicNegotiation
local CAP = DNS.capabilities

-- A globals table carrying everything the mod needs, so a test can remove one
-- thing at a time and assert precisely what that costs.
local function full_globals()
	return {
		Hooks = mock.make_hooks(),
		Network = { is_server = function() return true end },
		GroupAIStateBase = {
			on_hostage_state = function() end,
			on_simulation_started = function() end,
			on_simulation_ended = function() end,
			on_enemy_weapons_hot = function() end,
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
end

T.test("a complete game surface enables every lever", function()
	local c = CAP.probe(full_globals())
	T.truthy(c.ok)
	T.truthy(c.levers.anticipation)
	T.truthy(c.levers.control_window)
	T.truthy(c.levers.force)
	T.truthy(c.levers.trade)
end)

T.test("without the BLT hook system nothing is installable at all", function()
	local g = full_globals()
	g.Hooks = nil
	local c = CAP.probe(g)
	T.falsy(c.ok)
	T.falsy(c.levers.anticipation)
	T.falsy(c.levers.control_window)
	T.falsy(c.levers.force)
	T.falsy(c.levers.trade)
end)

T.test("a Hooks table missing PreHook or PostHook is not usable", function()
	local g = full_globals()
	g.Hooks = { PostHook = function() end }
	T.falsy(CAP.probe(g).ok)

	g.Hooks = { PreHook = function() end }
	T.falsy(CAP.probe(g).ok)
end)

T.test("losing the assault-start method disables only the levers that ride it", function()
	local g = full_globals()
	g.GroupAIStateBesiege._begin_assault_task = nil
	local c = CAP.probe(g)
	T.falsy(c.levers.anticipation)
	T.falsy(c.levers.force)
	T.truthy(c.levers.control_window, "the control-window lever hooks a different method")
	T.truthy(c.levers.trade)
end)

T.test("losing the regroup-end method disables only the control-window lever", function()
	local g = full_globals()
	g.GroupAIStateBesiege._end_regroup_task = nil
	local c = CAP.probe(g)
	T.falsy(c.levers.control_window)
	T.truthy(c.levers.anticipation)
	T.truthy(c.levers.force)
end)

T.test("losing the trade countdown method disables only the trade lever", function()
	local g = full_globals()
	g.TradeManager.set_trade_countdown = nil
	local c = CAP.probe(g)
	T.falsy(c.levers.trade)
	T.truthy(c.levers.anticipation)
	T.truthy(c.levers.control_window)
	T.truthy(c.levers.force)
end)

T.test("losing TradeManager entirely disables the trade lever without touching the rest", function()
	local g = full_globals()
	g.TradeManager = nil
	local c = CAP.probe(g)
	T.falsy(c.levers.trade)
	T.truthy(c.levers.anticipation)
	T.truthy(c.ok, "the assault levers alone are still worth installing")
end)

T.test("losing GroupAIStateBesiege leaves no assault lever and makes the probe not ok", function()
	local g = full_globals()
	g.GroupAIStateBesiege = nil
	local c = CAP.probe(g)
	T.falsy(c.levers.anticipation)
	T.falsy(c.levers.control_window)
	T.falsy(c.levers.force)
	T.falsy(c.ok, "with no assault lever there is no mod")
end)

T.test("a method that is present but not callable counts as missing", function()
	local g = full_globals()
	g.GroupAIStateBesiege._begin_assault_task = "not a function"
	T.falsy(CAP.probe(g).levers.anticipation)
end)

T.test("probing a nil or malformed globals table reports nothing available, without throwing", function()
	for _, bad in ipairs({ "globals", 42 }) do
		local c = CAP.probe(bad)
		T.falsy(c.ok)
		T.falsy(c.levers.anticipation)
	end
	local c = CAP.probe(nil)
	T.falsy(c.ok)
end)

T.test("losing the hook surface leaves no lever claimed at all", function()
	local g = full_globals()
	g.Hooks = nil
	local probe = CAP.probe(g)
	T.falsy(probe.ok)
	for name, available in pairs(probe.levers) do
		T.falsy(available, "lever '" .. name .. "' must not be claimed without a hook surface")
	end
end)
