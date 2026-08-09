-- Dynamic Negotiation System :: hook installation
--
-- Eight SuperBLT hooks, and nothing else. Every one of them:
--   * is feature-detected -- a class or method this game build does not have is
--     logged and skipped, never fatal;
--   * chains rather than replaces. Only PreHook/PostHook are used, so other mods
--     hooking the same methods still run, in either order, unaffected;
--   * is wrapped so nothing can escape into engine code. These bodies execute in
--     the middle of the assault cycle; an error thrown here is a crash there.
--
-- The bodies themselves are one line each: all logic lives in runtime/controller.

local DNS = _G.DynamicNegotiation
local U = DNS.util
local CT = DNS.controller

local H = {}
DNS.hooks = H

H._installed = false

-- Every hook id the mod can install, in installation order. Tests iterate this, so
-- a hook added without a matching id here is a test failure, not a silent gap.
H.IDS = {
	"DNS_BeginAssaultPre",
	"DNS_BeginAssaultPost",
	"DNS_EndRegroupPost",
	"DNS_HostageState",
	"DNS_SimStarted",
	"DNS_SimEnded",
	"DNS_TradeUpdate",
	"DNS_HostageTraded",
}

-- Install one hook. `kind` is "PreHook" or "PostHook". Returns true if it went in.
-- The body is wrapped in util.try so a fault inside the mod is a logged no-op
-- rather than an exception raised inside GroupAIStateBesiege.
local function attach(globals, kind, class_name, method, id, body)
	local hooks = globals.Hooks
	local class = globals[class_name]
	if type(class) ~= "table" or type(class[method]) ~= "function" then
		DNS.log:debug("skip %s:%s (not present in this game build)", class_name, method)
		return false
	end

	local ok = U.try(function()
		hooks[kind](hooks, class, method, id, function(...)
			U.try(body, ...)
		end)
	end)
	if not ok then
		DNS.log:warn("could not hook %s:%s", class_name, method)
		return false
	end
	return true
end

-- Install every hook whose capability the probe found. Idempotent: returns true
-- only on the call that actually installed something.
function H.install(globals)
	if H._installed then return false end
	if type(globals) ~= "table" then return false end

	local probe = DNS.capabilities.probe(globals)
	if not probe.ok then
		DNS.log:info("no usable assault lever in this game build; standing down")
		return false
	end

	local levers = probe.levers
	local installed = 0
	local function count(done) if done then installed = installed + 1 end end

	-- The assault-start bracket. The pre hook extends the hesitation delay so
	-- vanilla computes the whole anticipation phase from it; the post hook puts the
	-- vanilla table back and softens the committed force.
	if levers.anticipation or levers.force then
		count(attach(globals, "PreHook", "GroupAIStateBesiege", "_begin_assault_task",
			"DNS_BeginAssaultPre", function(state) CT.on_assault_begin_pre(state) end))
		count(attach(globals, "PostHook", "GroupAIStateBesiege", "_begin_assault_task",
			"DNS_BeginAssaultPost", function(state) CT.on_assault_begin_post(state) end))
	end

	-- Vanilla has just scheduled the next assault; extend the window before it.
	if levers.control_window then
		count(attach(globals, "PostHook", "GroupAIStateBesiege", "_end_regroup_task",
			"DNS_EndRegroupPost", function(state) CT.on_regroup_end(state) end))
	end

	-- The one boundary every hostage gain and loss passes through.
	count(attach(globals, "PostHook", "GroupAIStateBase", "on_hostage_state",
		"DNS_HostageState", function(state, held, key, police)
			CT.on_hostage_state(state, held, key, police)
		end))

	count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_started",
		"DNS_SimStarted", function() CT.on_simulation_started() end))
	count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_ended",
		"DNS_SimEnded", function() CT.on_simulation_ended() end))

	if levers.trade then
		-- The only per-frame hook the mod installs, and the only one that reaches
		-- clients. It early-outs on a one-per-second gate; see CT.tick_trade.
		count(attach(globals, "PostHook", "TradeManager", "update",
			"DNS_TradeUpdate", function(_trade, t) CT.tick_trade(t) end))
		-- PRE, not post: vanilla returns from on_hostage_traded without trading when
		-- a respawn is already pending, and only a pre hook can still see the state
		-- that decides it. See CT.on_trade_starting.
		count(attach(globals, "PreHook", "TradeManager", "on_hostage_traded",
			"DNS_HostageTraded", function(tm) CT.on_trade_starting(tm) end))
	end

	if installed == 0 then return false end

	H._installed = true
	DNS.log:info("%d hooks installed", installed)
	return true
end
