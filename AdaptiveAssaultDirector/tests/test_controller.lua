local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({
	"core/util.lua", "core/log.lua", "config.lua",
	"core/budget.lua", "core/session.lua",
	"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
	"runtime/controller.lua",
})
AAD.log.set_sink(function() end)

local C, CT, SS, B = AAD.config, AAD.controller, AAD.session, AAD.budget

local function fresh_deps(managers, clock)
	C.reset()
	local session = SS.new()
	SS.start(session, true)
	CT.init({
		config = C,
		snapshot = AAD.snapshot,
		tension = AAD.tension,
		levers = AAD.levers,
		session = session,
		budget = B.new(C.get("budget_cap"), clock or function() return 0 end),
		managers = managers,
		log = AAD.log,
	})
	return session
end

T.test("budget: skips exactly one run after an overrun", function()
	local now = 0
	local b = B.new(0.002, function() return now end)
	local ran = b.run(function() now = now + 0.010 end) -- blows the cap
	T.truthy(ran)
	T.eq(b.overruns, 1)
	T.falsy(b.run(function() end), "the next run is skipped")
	T.truthy(b.run(function() end), "then normal service resumes")
end)

T.test("controller: healthy tick pipeline produces multipliers", function()
	local managers = mock.make_managers({
		players = { mock.make_player(0.1) },
		downs = 5, alive = 1,
	})
	fresh_deps(managers)
	-- struggling crew: after enough ticks the high zone engages and eases off
	for i = 1, 80 do
		CT.tick(i * 0.5, 0.5)
	end
	local m = CT.multipliers()
	T.lt(m.force, 1, "struggling crew gets reduced force")
	T.lt(1, m.break_len, "and longer breaks")
end)

T.test("controller: tick respects tick_interval (no work between ticks)", function()
	local calls = 0
	local managers = mock.make_managers({})
	local orig = AAD.snapshot.collect
	AAD.snapshot.collect = function(m) calls = calls + 1 return orig(m) end
	fresh_deps(managers)
	CT.tick(10.0, 0.03)
	CT.tick(10.1, 0.03)
	CT.tick(10.2, 0.03)
	T.eq(calls, 1, "sub-interval ticks are free")
	CT.tick(10.0 + C.get("tick_interval") + 0.01, 0.03)
	T.eq(calls, 2)
	AAD.snapshot.collect = orig
end)

T.test("controller: nil snapshot means dormant, neutral multipliers, no retry this assault", function()
	local managers = mock.make_managers({})
	local session = fresh_deps(managers)
	managers.statistics = nil -- break the engine
	CT.tick(1, 0.5)
	T.truthy(session.dormant)
	local m = CT.multipliers()
	T.near(m.force, 1)
	CT.tick(2, 0.5)
	T.truthy(session.dormant, "stays dormant")
	CT.notify_assault_begin()
	T.falsy(session.dormant, "next assault retries")
end)

T.test("controller: disabled or client sessions return neutral", function()
	local managers = mock.make_managers({ players = { mock.make_player(0.1) }, downs = 5, alive = 1 })
	local session = fresh_deps(managers)
	for i = 1, 80 do CT.tick(i * 0.5, 0.5) end
	T.lt(CT.multipliers().force, 1)
	C.set("enabled", false)
	T.near(CT.multipliers().force, 1, 1e-6, "disable is immediate")
	C.set("enabled", true)
	session.is_host = false
	T.near(CT.multipliers().force, 1, 1e-6, "clients never adapt")
end)

T.test("controller: set_enabled(false) flips config", function()
	fresh_deps(mock.make_managers({}))
	CT.set_enabled(false)
	T.eq(C.get("enabled"), false)
	CT.set_enabled(true)
	T.eq(C.get("enabled"), true)
end)

T.test("controller: set_enabled works before init (main-menu toggle)", function()
	local fresh = mock.fresh_aad()
	mock.load_all({
		"core/util.lua", "core/log.lua", "config.lua",
		"core/budget.lua", "core/session.lua",
		"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
		"runtime/controller.lua",
	})
	fresh.log.set_sink(function() end)
	-- no controller.init: the menu can fire before any heist exists
	fresh.controller.set_enabled(false)
	T.eq(fresh.config.get("enabled"), false)
	fresh.controller.set_enabled(true)
	T.eq(fresh.config.get("enabled"), true)
	_G.AdaptiveAssaultDirector = AAD
end)

T.test("controller: game-clock reset also resets tension state (no cross-heist leak)", function()
	local managers = mock.make_managers({ players = { mock.make_player(0.1) }, downs = 5, alive = 1 })
	fresh_deps(managers)
	for i = 1, 80 do CT.tick(i * 0.5, 0.5) end
	T.lt(CT.multipliers().force, 1, "adapted before the reset")
	-- new heist: clock restarts; the old heist's tension must not carry over
	CT.tick(0.5, 0.5)
	T.near(CT.multipliers().force, 1, 1e-6, "fresh tension state after clock reset")
end)

T.test("controller: host status is evaluated live when is_host_fn is provided", function()
	local hosting = false
	local managers = mock.make_managers({ players = { mock.make_player(0.1) }, downs = 5, alive = 1 })
	C.reset()
	local session = SS.new()
	SS.start(session, false)
	CT.init({
		config = C, snapshot = AAD.snapshot, tension = AAD.tension,
		levers = AAD.levers, session = session,
		budget = AAD.budget.new(1, function() return 0 end),
		managers = managers, log = AAD.log,
		is_host_fn = function() return hosting end,
	})
	for i = 1, 80 do CT.tick(i * 0.5, 0.5) end
	T.near(CT.multipliers().force, 1, 1e-6, "not host: neutral even under pressure signals")
	hosting = true
	for i = 81, 160 do CT.tick(i * 0.5, 0.5) end
	T.lt(CT.multipliers().force, 1, "became host mid-session: director arms")
end)

T.test("controller: game-clock reset does not stall the tick", function()
	local calls = 0
	local managers = mock.make_managers({})
	local orig = AAD.snapshot.collect
	AAD.snapshot.collect = function(m) calls = calls + 1 return orig(m) end
	fresh_deps(managers)
	CT.tick(1000, 0.03)
	T.eq(calls, 1)
	-- new heist: the game timer restarts near zero
	CT.tick(1, 0.03)
	T.eq(calls, 2, "backwards clock treated as a fresh interval")
	AAD.snapshot.collect = orig
end)
