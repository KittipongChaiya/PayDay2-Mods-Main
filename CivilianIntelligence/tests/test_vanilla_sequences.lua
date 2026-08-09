-- Civilian Intelligence :: vanilla call sequences
--
-- The rest of the suite tests the mod against stand-ins built from how the engine
-- was BELIEVED to behave. That is how a forensic audit found eleven real defects
-- behind 308 passing tests: the mocks encoded the mod's own assumptions.
--
-- This file replays sequences taken directly from the decompiled source, with the
-- file and line each one comes from. Every test here failed when it was written.
-- If one of them ever passes for the wrong reason, the line reference is the thing
-- to go and re-read.

local T = _G.__CI_T
local mock = _G.__CI_mock

local CI

local function boot(opts)
	opts = opts or {}
	mock.install_engine({ is_server = opts.is_server, time = opts.time })
	CI = mock.fresh_ci()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "config/profiles.lua", "core/rng.lua",
		"core/capabilities.lua", "core/budget.lua",
		"mind/memory.lua", "mind/persona.lua", "mind/appraisal.lua", "mind/decide.lua",
		"runtime/percept.lua", "runtime/registry.lua", "runtime/controller.lua",
		"runtime/actuator.lua", "runtime/submission.lua", "runtime/hooks.lua",
	}) do mock.load(m) end
	CI.config.reset()
	_G.managers = { groupai = { state = function() return mock.group_ai_state({}) end } }
	CI.controller.on_simulation_started()
	return CI.controller
end

--============================================================================
-- S1 -- the civilian alerts ITSELF every detection pass
--============================================================================
-- civilianlogicidle.lua:397-411. For any civilian that is not `cool`,
-- _upd_detection synthesises `{"vo_cbt", data.m_pos}` and calls on_alert directly.
-- There is no source unit and the position is the civilian's own.

T.test("a civilian's own synthesised alert is not evidence of anything", function()
	local CT = boot()
	local own_pos = { 10, 20, 30 }
	local data = mock.logic_data({ key = "u1" })
	data.m_pos = own_pos

	for _ = 1, 20 do
		CT.on_alert(data, { "vo_cbt", own_pos })   -- verbatim vanilla shape
	end

	T.eq(CI.registry.get("u1"), nil,
		"a civilian talking to itself must not accumulate belief")
end)

T.test("a civilian never records itself as the threat it is avoiding", function()
	local CT = boot()
	local own_pos = { 10, 20, 30 }
	local data = mock.logic_data({ key = "u1", unit = { _dead = false } })
	data.m_pos = own_pos

	-- The self-alert shape, and the same shape with the civilian as source unit.
	CT.on_alert(data, { "vo_cbt", own_pos })
	CT.on_alert(data, { "bullet", own_pos, 200, 0, data.unit })

	local entry = CI.registry.get("u1")
	if entry then
		T.eq(entry.mem.threat_pos, nil, "the civilian's own position is not a threat position")
	end
end)

--============================================================================
-- S2 -- engine positions are LIVE vectors
--============================================================================
-- data.m_pos is unit:movement():m_pos() (copbrain.lua:424); attention m_pos/m_head_pos
-- are handler:get_ground_m_pos()/get_detection_m_pos() (coplogicbase.lua:776, 819).
-- The engine mutates these in place. Holding the reference means holding a tracker.

T.test("a remembered position is a snapshot, not a live tracker", function()
	local CT = boot()
	local live = { 100, 100, 100 }          -- stands in for the engine's mvector
	local data = mock.logic_data({ key = "u1" })

	CT.on_alert(data, { "bullet", live, 200, 0, { _dead = false } })
	local remembered = CI.registry.get("u1").mem.threat_pos
	T.neq(remembered, nil, "something was remembered")

	live[1], live[2], live[3] = 999, 999, 999   -- the criminal walks away

	T.neq(remembered[1], 999,
		"the remembered position followed the criminal -- that is a wallhack")
end)

--============================================================================
-- S3 -- on_alert fires repeatedly; the escalation callback is created ONCE
--============================================================================
-- civilianlogicidle.lua:221-228 guards with `if not my_data.delayed_alert_id then`.
-- Every later alert re-enters on_alert with that id already pending.

T.test("hesitation never accumulates past its own ceiling", function()
	local CT = boot()
	local cap = CI.config.get("react_delay_max_s")

	local em = { _delayed_clbks = { { "alert_u1", 100, function() end } } }
	function em:reschedule_delayed_clbk(id, t)
		for _, c in ipairs(self._delayed_clbks) do
			if c[1] == id then c[2] = t return end
		end
	end
	_G.managers.enemy = em

	local my_data = { delayed_alert_id = "alert_u1", delayed_clbks = { alert_u1 = true } }
	local data = mock.logic_data({ key = "u1", internal_data = my_data })

	-- One real alert builds a little belief, then vanilla calls on_alert many more
	-- times for the same pending callback.
	CT.on_alert(data, { "bullet", { 1, 2, 3 }, 200, 0, { _dead = false } })
	for _ = 1, 30 do
		CI.actuator.hesitate_reaction(data, CT.intent_for(data))
	end

	T.lte(em._delayed_clbks[1][2] - 100, cap,
		"the escalation was pushed " .. (em._delayed_clbks[1][2] - 100) ..
		"s past vanilla, but the cap is " .. cap .. "s -- the civilian may never panic")
end)

--============================================================================
-- S4 -- the idle -> flee handoff claims call_police_delay_t first
--============================================================================
-- civilianlogicidle.lua:257 sets it to t + 20 + 10*random() inside
-- _delayed_alert_clbk, BEFORE set_objective transitions to flee. CopLogicBase._exit
-- is `unit:brain():set_logic(...)` (coplogicbase.lua:177) -- synchronous -- so
-- CivilianLogicFlee.enter reads that value in the same call stack.
--
-- flee.enter then schedules "civ_call_police"..key at
--   math.max(data.call_police_delay_t or 0, t + lerp(1, 10, random))   (:95-101)

T.test("reporting is still delayed even though vanilla claimed the field first", function()
	local CT = boot()
	mock.set_time(50)

	local data = mock.logic_data({ key = "u1" })
	CT.on_alert(data, { "bullet", { 1, 2, 3 }, 200, 0, { _dead = false } })

	-- vanilla, civilianlogicidle.lua:257
	data.call_police_delay_t = 50 + 20 + 10 * 0.5      -- t + 25, mid-roll
	local vanilla_call_t = math.max(data.call_police_delay_t, 50 + 5)

	-- vanilla, civilianlogicflee.lua:95-101
	local my_data = {
		call_police_clbk_id = "civ_call_police_u1",
		delayed_clbks = { civ_call_police_u1 = true },
	}
	data.internal_data = my_data

	local em = { _delayed_clbks = { { "civ_call_police_u1", vanilla_call_t, function() end } } }
	function em:reschedule_delayed_clbk(id, t)
		for _, c in ipairs(self._delayed_clbks) do
			if c[1] == id then c[2] = t return end
		end
	end
	_G.managers.enemy = em

	local intent = CT.intent_for(data)
	T.gt(intent.report_delay_s, 0, "an unsure civilian should want to hesitate")

	CI.actuator.hesitate_report(data, intent)
	T.gt(em._delayed_clbks[1][2], vanilla_call_t,
		"the police call was not pushed later -- lever 2 is inert in normal play")
end)

--============================================================================
-- S5 -- vanilla clips the submission gain before the mod can measure it
--============================================================================
-- civilianlogicsurrender.lua:379:
--   my_data.submission_meter = math.min(my_data.submission_max, meter + adj)
-- with adj = amount * char_tweak.submission_intimidate (120 against a max of
-- 60..120), so one shout always maxes it and the observed delta is (max - before),
-- never the intended amount.
--
-- Compliance means submission_meter / submission_max >= 0.95 (:622).

T.test("the promised number of shouts actually makes a civilian comply", function()
	boot()
	local max_shouts = CI.config.get("max_shouts_to_comply")
	local intent = { compliance_mul = 1 / max_shouts, react_delay_s = 0, report_delay_s = 0,
	                 evac_shift_s = 0 }

	local my_data = { submission_meter = 0, submission_max = 120 }
	local data = mock.logic_data({ key = "u1", internal_data = my_data,
		char_tweak = { submission_intimidate = 120, intimidateable = true } })

	for _ = 1, max_shouts do
		CI.submission.capture_submission(my_data, data, 1)
		-- vanilla's own line, verbatim
		my_data.submission_meter = math.min(my_data.submission_max,
			my_data.submission_meter + 1 * data.char_tweak.submission_intimidate)
		CI.submission.scale_submission(my_data, intent)
	end

	T.gte(my_data.submission_meter / my_data.submission_max, 0.95,
		max_shouts .. " shouts left the civilian at " ..
		string.format("%.2f", my_data.submission_meter / my_data.submission_max) ..
		" of the meter; compliance needs 0.95")
end)

--============================================================================
-- S6 -- flee is re-entered whenever a civilian is shouted at and released
--============================================================================
-- data.run_away_next_chk_t lives on the persistent logic data and survives logic
-- transitions, so a shift added on every CivilianLogicFlee.enter compounds.

T.test("the evacuation shift does not compound across flee re-entries", function()
	local CT = boot()
	mock.set_time(10)
	local spread = CI.config.get("evac_delay_spread_s")

	local data = mock.logic_data({ key = "u1", internal_data = {},
		char_tweak = { run_away_delay = { 5, 20 }, intimidateable = true } })
	CT.on_alert(data, { "bullet", { 1, 2, 3 }, 200, 0, { _dead = false } })

	local intent = CT.intent_for(data)
	local baseline = 10 + 12.5                       -- t + midpoint of run_away_delay

	for _ = 1, 5 do
		data.run_away_next_chk_t = nil               -- a fresh flee episode
		CI.actuator.shift_evacuation(data, intent)
	end
	local single = data.run_away_next_chk_t

	for _ = 1, 5 do                                  -- flee re-entered without a reset
		CI.actuator.shift_evacuation(data, intent)
	end

	T.lte(math.abs(data.run_away_next_chk_t - single), 1e-6,
		"re-entering flee moved the run-away check a further " ..
		string.format("%.1f", data.run_away_next_chk_t - single) ..
		"s; the spread is only " .. spread .. "s")
end)

--============================================================================
-- S7 -- disposal has to release everything, not just the memory
--============================================================================

T.test("releasing a civilian releases its personality and its generator stream", function()
	boot()
	CI.registry.touch("u1", { _dead = false }, 0)
	CI.persona.for_key("u1", 0.7)
	CI.rng:stream("u1")

	local personas_before = CI.persona.count()
	local streams_before = CI.rng:stream_count()

	CI.registry.forget("u1")

	T.lt(CI.persona.count(), personas_before, "the personality was not released")
	T.lt(CI.rng:stream_count(), streams_before, "the generator stream was not released")
end)

--============================================================================
-- S8 -- a refused engine call must be reported as refused
--============================================================================

T.test("a lever reports failure when the engine would not do what it asked", function()
	boot()
	local hostile = { _delayed_clbks = { { "x", 5, function() end } } }
	function hostile:reschedule_delayed_clbk() error("this build has no such method") end
	_G.managers.enemy = hostile

	T.falsy(CI.actuator.delay_callback({ delayed_clbks = { x = true } }, "x", 3),
		"the lever claimed success after the engine refused")
end)

--============================================================================
-- S9 -- the decision path is the expensive one and must respect the budget
--============================================================================

T.test("the frame budget bounds the expensive path, not just observation", function()
	local CT = boot()
	CI.config.set("max_events_per_frame", 2)
	CI.budget.reset(2)
	mock.set_time(5)

	local data = mock.logic_data({ key = "u1" })
	CT.on_alert(data, { "bullet", { 1, 2, 3 }, 200, 0, { _dead = false } })

	-- intent_for is the expensive path: a config snapshot, a world probe, a persona,
	-- a memory snapshot, an appraisal and a decision. Once the frame ceiling is
	-- spent it must return the identity intent rather than doing all of that again.
	mock.set_time(6)
	CI.budget.reset(1)
	T.gt(CT.intent_for(data).report_delay_s, 0, "the first call this frame does the work")

	local over_budget = CT.intent_for(data)
	T.eq(over_budget.report_delay_s, 0,
		"intent_for kept working past the frame ceiling -- the budget bounds only observation")
	T.eq(over_budget.compliance_mul, 1, "and an over-budget civilian must be exactly vanilla")
end)

--============================================================================
-- S10 -- the diagnostic has to actually reach the player
--============================================================================

T.test("the selftest prints at default settings", function()
	boot()
	mock.load("selftest.lua")
	CI.config.set("log_level", 0)          -- the shipped default
	mock.clear_log()

	CI.selftest()

	T.gt(#mock.log_lines(), 0,
		"selftest produced no output at the default log level, so a player sees nothing")
end)
