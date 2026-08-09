-- gate.lua -- the loud gate. This is the mod's defining constraint: outside a
-- live alarm on the host, nothing this mod contains may run.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(groupai_opts)
	mock.install_engine({ groupai = groupai_opts })
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("core/profiles.lua")
	ns.budget = mock.load("core/budget.lua")
	local G = mock.load("gate.lua")
	return G, ns
end

-- Host, alarm raised, stealth over: the one state in which the mod works.
local LOUD = { whisper_mode = false, enemy_weapons_hot = true }

T.test("the gate is shut during stealth", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	G:evaluate(0)
	T.falsy(G:is_open())
end)

T.test("the gate is shut before the alarm even when stealth is not possible", function()
	-- Levels with no stealth phase start with whisper_mode already false. That
	-- alone must not be read as "we are in a firefight".
	local G = fresh({ whisper_mode = false, enemy_weapons_hot = false })
	G:evaluate(0)
	T.falsy(G:is_open(), "no alarm means no loud, whatever whisper_mode says")
end)

T.test("the gate is shut while stealth is still live even if weapons went hot", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = true })
	G:evaluate(0)
	T.falsy(G:is_open())
end)

T.test("the gate opens on the host once the alarm is up and stealth is over", function()
	local G = fresh(LOUD)
	G:evaluate(0)
	T.truthy(G:is_open())
end)

T.test("the gate never opens on a client", function()
	local G = fresh(LOUD)
	mock.set_server(false)
	G:evaluate(0)
	T.falsy(G:is_open(), "combat decisions are the host's; a client instance is inert")
end)

T.test("the gate is shut when the mod is switched off", function()
	local G, ns = fresh(LOUD)
	ns.config:set("enabled", false)
	G:evaluate(0)
	T.falsy(G:is_open())
end)

T.test("the gate is shut once the budget has detached the mod", function()
	local G, ns = fresh(LOUD)
	ns.budget._detached = true
	G:evaluate(0)
	T.falsy(G:is_open(), "detachment must actually stop the mod, not just its stages")
end)

T.test("the gate is shut when there is no group AI state at all", function()
	local G = fresh(LOUD)
	_G.managers.groupai = nil
	G:evaluate(0)
	T.falsy(G:is_open(), "between heists there is no state to ask")
end)

T.test("evaluating with a broken group AI state does not raise", function()
	local G = fresh(LOUD)
	_G.managers.groupai = { state = function() error("engine is mid-teardown") end }
	G:evaluate(0)
	T.falsy(G:is_open())
end)

T.test("re-entering stealth shuts the gate again", function()
	local G = fresh(LOUD)
	G:evaluate(0)
	T.truthy(G:is_open())
	mock.groupai():_set_whisper(true)
	G:evaluate(1)
	T.falsy(G:is_open(), "a mission that returns to stealth must switch the mod back off")
end)

T.test("opening is announced exactly once per transition", function()
	local G, ns = fresh(LOUD)
	local opens = 0
	ns.events:subscribe("loud_opened", "test", function() opens = opens + 1 end)
	for t = 1, 5 do G:evaluate(t) end
	T.eq(opens, 1, "a tick that changes nothing must not re-announce")
end)

T.test("closing is announced exactly once per transition", function()
	local G, ns = fresh(LOUD)
	local closes = 0
	ns.events:subscribe("loud_closed", "test", function() closes = closes + 1 end)
	G:evaluate(0)
	mock.groupai():_set_whisper(true)
	for t = 1, 5 do G:evaluate(t) end
	T.eq(closes, 1)
end)

T.test("the alarm listener opens the gate without waiting for a tick", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	G:register_listener()
	G:evaluate(0)
	T.falsy(G:is_open())
	mock.groupai():_go_loud()
	T.truthy(G:is_open(), "the engine's own enemy_weapons_hot event is the trigger")
end)

T.test("registering the listener twice does not double-register", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	G:register_listener()
	G:register_listener()
	local n = 0
	for _ in pairs(mock.groupai()._listeners) do n = n + 1 end
	T.eq(n, 1)
end)

T.test("reset shuts the gate and forgets that it ever opened", function()
	local G = fresh(LOUD)
	G:evaluate(0)
	T.truthy(G:has_ever_opened())
	G:reset()
	T.falsy(G:is_open())
	T.falsy(G:has_ever_opened(), "a new heist starts from scratch")
end)

T.test("has_ever_opened stays true after the gate shuts again", function()
	local G = fresh(LOUD)
	G:evaluate(0)
	mock.groupai():_set_whisper(true)
	G:evaluate(1)
	T.falsy(G:is_open())
	T.truthy(G:has_ever_opened(), "the patches installed at the first alarm are still installed")
end)

T.test("the reason for being shut is reportable", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	G:evaluate(0)
	T.truthy(tostring(G:reason()):find("stealth"), "a player asking why nothing happens deserves an answer")
end)

T.test("registering the listener with no group AI state fails quietly", function()
	-- The crash: this runs during engine start-up, when networkgamesetup is first
	-- required, and there is no heist and no group AI state. Signalling that with
	-- error() -- even inside a pcall -- is fatal under SuperBLT.
	local G = fresh(LOUD)
	_G.managers.groupai = nil
	local ok, result = pcall(function() return G:register_listener() end)
	T.truthy(ok, "register_listener raised: " .. tostring(result))
	T.falsy(result, "and it reports that it did not register")
	T.falsy(G:listening())
end)

T.test("registering the listener with no managers at all fails quietly", function()
	local G = fresh(LOUD)
	_G.managers = nil
	T.truthy(pcall(function() return G:register_listener() end))
	T.falsy(G:listening())
end)

T.test("a group AI state that raises does not propagate", function()
	local G = fresh(LOUD)
	_G.managers.groupai = { state = function() error("mid-teardown") end }
	T.truthy(pcall(function() return G:register_listener() end))
	T.falsy(G:listening())
end)

T.test("failing to register is not logged as a crisis every tick", function()
	local G = fresh(LOUD)
	_G.managers.groupai = nil
	mock.clear_log()
	for _ = 1, 50 do G:register_listener() end
	T.eq(#mock.log_lines(), 0, "the normal pre-heist state must be silent")
end)

T.test("registration succeeds once a state appears", function()
	local G = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	local saved = _G.managers.groupai
	_G.managers.groupai = nil
	T.falsy(G:register_listener())
	_G.managers.groupai = saved
	T.truthy(G:register_listener(), "the retry takes as soon as there is something to hold it")
	T.truthy(G:listening())
end)
