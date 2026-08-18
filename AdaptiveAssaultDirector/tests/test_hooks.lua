local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({
	"core/util.lua", "core/log.lua", "config.lua",
	"core/budget.lua", "core/session.lua",
	"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
	"runtime/controller.lua", "runtime/hooks.lua",
})
AAD.log.set_sink(function() end)

local C, CT, SS, HK = AAD.config, AAD.controller, AAD.session, AAD.hooks

-- Force the controller to a fixed multiplier set so hook arithmetic is exact.
local function pin_multipliers(m)
	CT.multipliers = function() return m end
end

local function fresh_env()
	C.reset()
	local session = SS.new()
	SS.start(session, true)
	CT.init({
		config = C, snapshot = AAD.snapshot, tension = AAD.tension,
		levers = AAD.levers, session = session,
		budget = AAD.budget.new(1, function() return 0 end),
		managers = mock.make_managers({}), log = AAD.log,
	})
	HK._installed = false
	HK._pool_saved = nil
	local Besiege = mock.besiege_class()
	local env = { Hooks = mock.make_hooks(), GroupAIStateBesiege = Besiege }
	HK.install(env)
	return env, Besiege.new(3), session
end

T.test("hooks: assault force is scaled at _begin_assault_task", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 0.7, force_pool = 1, sustain = 1, break_len = 1 })
	b:_begin_assault_task()
	-- vanilla: ceil(7 * 1) = 7; scaled: ceil(7 * 0.7) = 5
	T.eq(b._task_data.assault.force, 5)
end)

T.test("hooks: force_pool tweak is clone-on-write scaled and restored at assault end", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 0.5, sustain = 1, break_len = 1 })
	local vanilla_pool = { 20, 40, 60, 80 }
	b:_begin_assault_task()
	for i, v in ipairs(vanilla_pool) do
		T.near(b._tweak_data.assault.force_pool[i], v * 0.5, 1e-6, "scaled index " .. i)
	end
	b._task_data.regroup.active = true
	b:_end_regroup_task()
	for i, v in ipairs(vanilla_pool) do
		T.near(b._tweak_data.assault.force_pool[i], v, 1e-6, "restored index " .. i)
	end
end)

T.test("hooks: sustain phase_end_t is scaled exactly once per assault", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 1, sustain = 0.5, break_len = 1 })
	b:_begin_assault_task()
	b:update(31, 0.1)  -- past anticipation
	b:_upd_assault_task() -- -> build
	b:update(47, 0.1)  -- past build
	b:_upd_assault_task() -- -> sustain; vanilla midpoint = (100+200)/2 = 150
	T.eq(b._task_data.assault.phase, "sustain")
	T.near(b._task_data.assault.phase_end_t, 47 + 150 * 0.5, 1e-6)
	local once = b._task_data.assault.phase_end_t
	b:update(48, 0.1)
	b:_upd_assault_task()
	T.near(b._task_data.assault.phase_end_t, once, 1e-6, "not re-scaled on later ticks")
end)

T.test("hooks: break length is scaled only when vanilla set next_dispatch_t", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 1, sustain = 1, break_len = 2 })
	b:update(100, 0.1)
	b._task_data.regroup.active = true
	b:_end_regroup_task()
	-- vanilla: 100 + 20; scaled delay component: 100 + 20 * 2
	T.near(b._task_data.assault.next_dispatch_t, 140, 1e-6)
	-- and when regroup was NOT active the field stays untouched
	local before = b._task_data.assault.next_dispatch_t
	b:_end_regroup_task()
	T.near(b._task_data.assault.next_dispatch_t, before, 1e-6)
end)

T.test("hooks: besiege update drives the controller tick", function()
	local env, b = fresh_env()
	local ticked = {}
	local orig = CT.tick
	CT.tick = function(t, dt) ticked[#ticked + 1] = t end
	b:update(5, 0.03)
	T.eq(#ticked, 1)
	T.eq(ticked[1], 5)
	CT.tick = orig
end)

T.test("hooks: _begin_assault_task clears dormancy for the retry", function()
	local _, b, session = fresh_env()
	pin_multipliers({ force = 1, force_pool = 1, sustain = 1, break_len = 1 })
	session.dormant = true
	b:_begin_assault_task()
	T.falsy(session.dormant)
end)

T.test("hooks: neutral multipliers leave vanilla values byte-identical", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 1, sustain = 1, break_len = 1 })
	b:_begin_assault_task()
	T.eq(b._task_data.assault.force, 7)
	T.near(b._tweak_data.assault.force_pool[3], 60, 1e-9, "pool untouched at x1.0")
end)

T.test("hooks: uninstall removes every hook and restores tweaks", function()
	local env, b = fresh_env()
	pin_multipliers({ force = 0.7, force_pool = 0.5, sustain = 1, break_len = 1 })
	b:_begin_assault_task()
	T.near(b._tweak_data.assault.force_pool[3], 30, 1e-6, "scaled while installed")
	HK.uninstall(env)
	-- the restore must land on the instance whose pool was actually scaled
	T.near(b._tweak_data.assault.force_pool[3], 60, 1e-6, "uninstall restored the scaled pool")
	local b2 = env.GroupAIStateBesiege.new(3)
	b2:_begin_assault_task()
	T.eq(b2._task_data.assault.force, 7, "vanilla arithmetic after uninstall")
end)

T.test("hooks: sustain scaling re-arms on the next assault", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 1, sustain = 0.5, break_len = 1 })
	-- assault 1: reach sustain, scaled once
	b:_begin_assault_task()
	b:update(31, 0.1)
	b:_upd_assault_task()
	b:update(47, 0.1)
	b:_upd_assault_task()
	T.near(b._task_data.assault.phase_end_t, 47 + 75, 1e-6, "first assault scaled")
	-- finish assault 1 through fade and regroup
	b._task_data.assault.phase = "fade"
	b._task_data.assault.phase_end_t = 0
	b:update(60, 0.1)
	b:_upd_assault_task()
	b:_end_regroup_task()
	-- assault 2: the once-per-assault latch must have re-armed
	b:update(100, 0.1)
	b:_begin_assault_task()
	b:update(131, 0.1)
	b:_upd_assault_task()
	b:update(147, 0.1)
	b:_upd_assault_task()
	T.eq(b._task_data.assault.phase, "sustain")
	T.near(b._task_data.assault.phase_end_t, 147 + 75, 1e-6, "second assault scaled too")
end)

T.test("hooks: a new assault re-derives the pool scale from vanilla (no stale or compound scale)", function()
	local _, b = fresh_env()
	pin_multipliers({ force = 1, force_pool = 0.5, sustain = 1, break_len = 1 })
	b:_begin_assault_task()
	T.near(b._tweak_data.assault.force_pool[3], 30, 1e-6)
	-- the next assault begins with a different multiplier and no regroup in
	-- between (abnormal assault end): restore-before-scale must re-derive
	-- from vanilla 60, not skip on the stale latch (30) or compound (24)
	pin_multipliers({ force = 1, force_pool = 0.8, sustain = 1, break_len = 1 })
	b:_begin_assault_task()
	T.near(b._tweak_data.assault.force_pool[3], 48, 1e-6, "fresh scale from vanilla")
end)
