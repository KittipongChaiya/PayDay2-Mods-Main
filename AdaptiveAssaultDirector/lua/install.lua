-- Adaptive Assault Director :: hook installation. Runs when the game loads
-- groupaistatebesiege.lua, so GroupAIStateBesiege, managers and Network all
-- exist. Hooks are installed unconditionally -- they are provably inert
-- while the controller gates them off -- and host-ness is evaluated LIVE
-- through is_host_fn, because this file runs once per process: freezing the
-- first heist's host flag would brick the mod for players whose first
-- session is a join-as-client.

dofile(ModPath .. "lua/init.lua")

local AAD = _G.AdaptiveAssaultDirector

if AAD._installed_game then
	return
end

AAD._installed_game = true

local function is_host()
	return Network and Network:is_server() and true or false
end

local session = AAD.session.new()
AAD._session = session

AAD.session.start(session, is_host())
AAD.controller.init({
	config = AAD.config,
	snapshot = AAD.snapshot,
	tension = AAD.tension,
	levers = AAD.levers,
	session = session,
	budget = AAD.budget.new(AAD.config.get("budget_cap"), os.clock),
	managers = managers,
	log = AAD.log,
	is_host_fn = is_host,
})

AAD.hooks.install(_G)
AAD.log.info("installed, v" .. AAD.version .. (is_host() and " (hosting)" or " (client at load; host status evaluated live)"))
