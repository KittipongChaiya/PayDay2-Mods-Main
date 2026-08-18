-- End-to-end: mock besiege + mock managers + real controller/hooks pipeline
-- driven through whole assault cycles, asserting multiplier trajectories.

local mock = _G.__AAD_mock
local T = _G.__AAD_T

local MODULES = {
	"core/util.lua", "core/log.lua", "config.lua",
	"core/budget.lua", "core/session.lua",
	"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
	"runtime/controller.lua", "runtime/hooks.lua",
}

-- One simulated heist: returns the force committed at the SECOND assault and
-- the break scheduled after the first, under a scripted crew condition.
local function simulate(crew)
	local AAD = mock.fresh_aad()
	mock.load_all(MODULES)
	AAD.log.set_sink(function() end)
	local C = AAD.config
	C.reset()
	C.set("strength", 1)

	local opts = {
		players = {},
		kills = 0,
		enemies = { e1 = {}, e2 = {}, e3 = {}, e4 = {}, e5 = {} },
	}
	for i = 1, crew.players do
		opts.players[i] = mock.make_player(crew.health)
	end
	opts.alive = crew.players
	local managers = mock.make_managers(opts)

	local session = AAD.session.new()
	AAD.session.start(session, true)
	AAD.controller.init({
		config = C, snapshot = AAD.snapshot, tension = AAD.tension,
		levers = AAD.levers, session = session,
		budget = AAD.budget.new(1, function() return 0 end),
		managers = managers, log = AAD.log,
	})

	local Besiege = mock.besiege_class()
	local env = { Hooks = mock.make_hooks(), GroupAIStateBesiege = Besiege }
	AAD.hooks.install(env)
	local b = Besiege.new(3)

	-- The mock copies opts.downs into the state field once at creation;
	-- the downs counter is a raw FIELD read by snapshot, so the scripted
	-- scenario must write it on the live state table each step.
	local state = managers.groupai:state()

	-- 120 seconds of "assault in progress" under the scripted condition.
	b:_begin_assault_task()
	local first_force = b._task_data.assault.force
	for i = 1, 240 do
		local t = i * 0.5
		state._downs_during_assault = crew.downs_by and crew.downs_by(t) or 0
		opts.kills = crew.kills_by and crew.kills_by(t) or 0
		b:update(t, 0.5)
		b:_upd_assault_task()
	end

	-- End the assault: force the fade -> regroup -> break path.
	b._task_data.assault.phase = "fade"
	b._task_data.assault.phase_end_t = 0
	b:update(121, 0.5)
	b:_upd_assault_task()
	b:_end_regroup_task()
	local break_end = b._task_data.assault.next_dispatch_t

	-- Second assault begins with the adapted multipliers.
	b:update(125, 0.5)
	b:_begin_assault_task()

	return {
		first_force = first_force,
		second_force = b._task_data.assault.force,
		break_len = break_end - 121,
	}
end

T.test("integration: drowning crew gets an easier second assault and a longer break", function()
	local r = simulate({
		players = 2,
		health = 0.15,
		downs_by = function(t) return math.floor(t / 20) end, -- a down every 20s
	})
	T.lt(r.second_force, r.first_force, "second assault force reduced")
	T.lt(20, r.break_len, "break longer than the vanilla 20s")
end)

T.test("integration: stomping crew gets a harder second assault and a shorter break", function()
	local r = simulate({
		players = 4,
		health = 1.0,
		kills_by = function(t) return math.floor(t * 2) end, -- 2 kills/s
	})
	T.lt(r.first_force, r.second_force, "second assault force increased")
	T.lt(r.break_len, 20, "break shorter than the vanilla 20s")
end)

T.test("integration: an average crew stays at exactly vanilla numbers", function()
	local r = simulate({ players = 4, health = 0.85 })
	T.eq(r.second_force, r.first_force)
	T.near(r.break_len, 20, 1e-6)
end)
