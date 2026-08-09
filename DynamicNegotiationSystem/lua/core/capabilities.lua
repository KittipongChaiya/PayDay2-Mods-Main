-- Dynamic Negotiation System :: runtime feature detection
--
-- Everything the mod does rests on four vanilla methods existing. A game update,
-- a different GroupAI state, or another mod replacing one of them must cost
-- exactly the lever that needed it -- never a crash, and never a lever that
-- installs against a method it cannot actually reach.
--
-- probe() is pure: it inspects a globals-like table, so the whole matrix is
-- verified headless.

local DNS = _G.DynamicNegotiation

local CAP = {}
DNS.capabilities = CAP

local function has_method(container, name)
	return type(container) == "table" and type(container[name]) == "function"
end

-- The methods each lever hooks. Adding a lever means adding a row here; nothing
-- else has to learn about its requirements.
CAP.REQUIREMENTS = {
	anticipation   = { { "GroupAIStateBesiege", "_begin_assault_task" } },
	control_window = { { "GroupAIStateBesiege", "_end_regroup_task" } },
	force          = { { "GroupAIStateBesiege", "_begin_assault_task" } },
	trade          = { { "TradeManager", "update" }, { "TradeManager", "set_trade_countdown" } },
}

function CAP.probe(globals)
	local levers = {}
	for name in pairs(CAP.REQUIREMENTS) do levers[name] = false end

	local result = { hooks = false, levers = levers, ok = false }
	if type(globals) ~= "table" then return result end

	-- Without both hook kinds nothing can be installed, so nothing is claimed.
	local hooks = globals.Hooks
	result.hooks = has_method(hooks, "PreHook") and has_method(hooks, "PostHook")
	if not result.hooks then return result end

	for name, requirements in pairs(CAP.REQUIREMENTS) do
		local available = true
		for _, req in ipairs(requirements) do
			if not has_method(globals[req[1]], req[2]) then
				available = false
				break
			end
		end
		levers[name] = available
	end

	-- The assault levers are the mod. With none of them reachable there is nothing
	-- worth installing, whatever else the game still offers.
	result.ok = levers.anticipation or levers.control_window or levers.force
	return result
end
