-- Civilian Intelligence :: the actuator
--
-- The only module that writes to the game. Five levers, each an adjustment to a value
-- vanilla is about to read -- never a replacement for a decision vanilla makes.
--
-- This is where invariants I1, I2 and I6 stop being claims about arithmetic and
-- become claims about the engine, so most of what is below asks "can this ever write
-- something unfair" rather than "does it work".

local T = _G.__CI_T
local mock = _G.__CI_mock

local CI, AC

local function boot()
	mock.install_engine()
	CI = mock.fresh_ci()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "config/profiles.lua", "core/rng.lua",
		"core/capabilities.lua", "core/budget.lua",
		"mind/memory.lua", "mind/persona.lua", "mind/appraisal.lua", "mind/decide.lua",
		"runtime/percept.lua", "runtime/registry.lua", "runtime/controller.lua",
		"runtime/actuator.lua", "runtime/submission.lua",
	}) do mock.load(m) end
	CI.config.reset()
	AC = CI.actuator
	return AC
end

-- An EnemyManager stand-in holding the delayed-callback list in vanilla's shape:
-- an array of {id, exec_t, clbk} kept sorted by exec_t.
local function enemy_manager(scheduled)
	local em = { _delayed_clbks = {}, reschedules = {} }
	for id, t in pairs(scheduled or {}) do
		em._delayed_clbks[#em._delayed_clbks + 1] = { id, t, function() end }
	end
	function em:reschedule_delayed_clbk(id, exec_t)
		for _, c in ipairs(self._delayed_clbks) do
			if c[1] == id then
				c[2] = exec_t
				self.reschedules[#self.reschedules + 1] = { id = id, t = exec_t }
				return
			end
		end
		error("reschedule_delayed_clbk called for an unscheduled id: " .. tostring(id))
	end
	return em
end

local function with_enemy(em)
	_G.managers = _G.managers or {}
	_G.managers.enemy = em
	return em
end

local function intent(over)
	local i = CI.decide.identity(CI.config.snapshot())
	for k, v in pairs(over or {}) do i[k] = v end
	return i
end

--============================================================================
-- I1 / I2 -- rescheduling can only ever move a callback later
--============================================================================

T.test("a reschedule never moves a callback earlier", function()
	boot()
	local em = with_enemy(enemy_manager({ alert_u1 = 100 }))
	local my_data = { delayed_clbks = { alert_u1 = true } }

	AC.delay_callback(my_data, "alert_u1", -50)
	T.eq(em._delayed_clbks[1][2], 100, "a negative delay is refused outright")

	AC.delay_callback(my_data, "alert_u1", 0)
	T.eq(#em.reschedules, 0, "and a zero delay does not even touch the engine")

	AC.delay_callback(my_data, "alert_u1", 3)
	T.eq(em._delayed_clbks[1][2], 103, "a positive delay is added to the scheduled time")
end)

T.test("a callback that is not scheduled is never rescheduled", function()
	-- EnemyManager:reschedule_delayed_clbk raises a debug_pause when the id is not
	-- in its list. The bookkeeping table CopLogicBase maintains is what tells us,
	-- and checking it is the difference between working and spamming the log.
	boot()
	local em = with_enemy(enemy_manager({}))
	local my_data = { delayed_clbks = { alert_u1 = true } }
	T.truthy(pcall(function() AC.delay_callback(my_data, "alert_u1", 3) end),
		"an id the engine does not have must not raise")
	T.eq(#em.reschedules, 0, "and must not be rescheduled")

	local no_bookkeeping = { delayed_clbks = nil }
	AC.delay_callback(no_bookkeeping, "alert_u1", 3)
	T.eq(#em.reschedules, 0, "nor is one the logic never registered")
end)

T.test("delaying survives a missing or hostile engine", function()
	boot()
	_G.managers = {}
	T.truthy(pcall(function() AC.delay_callback({ delayed_clbks = { x = true } }, "x", 3) end),
		"no enemy manager at all is survivable")

	local hostile = { _delayed_clbks = { { "x", 5, function() end } } }
	function hostile:reschedule_delayed_clbk() error("engine said no") end
	with_enemy(hostile)
	T.truthy(pcall(function() AC.delay_callback({ delayed_clbks = { x = true } }, "x", 3) end),
		"an engine method that throws is survivable")
end)

--============================================================================
-- lever 1 -- reaction hesitation
--============================================================================

T.test("hesitation is added to the escalation vanilla just scheduled", function()
	boot()
	local em = with_enemy(enemy_manager({ alert_u1 = 100 }))
	local data = mock.logic_data({ key = "u1", internal_data = {
		delayed_alert_id = "alert_u1", delayed_clbks = { alert_u1 = true },
	} })
	AC.hesitate_reaction(data, intent({ react_delay_s = 2 }))
	T.eq(em._delayed_clbks[1][2], 102, "the civilian panics two seconds later")
end)

T.test("a civilian with nothing scheduled is left entirely alone", function()
	boot()
	local em = with_enemy(enemy_manager({ alert_u1 = 100 }))
	local data = mock.logic_data({ key = "u1", internal_data = {} })
	AC.hesitate_reaction(data, intent({ react_delay_s = 2 }))
	T.eq(#em.reschedules, 0, "no escalation pending means nothing to delay")
end)

--============================================================================
-- lever 2 -- reporting hesitation
--============================================================================

local function fleeing(id)
	return mock.logic_data({ key = "u1", internal_data = {
		call_police_clbk_id = id,
		delayed_clbks = { [id] = true },
	} })
end

T.test("reporting delays the callback flee.enter registered", function()
	boot()
	local em = with_enemy(enemy_manager({ civ_call_police_u1 = 200 }))
	AC.hesitate_report(fleeing("civ_call_police_u1"), intent({ report_delay_s = 4 }))
	T.eq(em._delayed_clbks[1][2], 204, "the police call moves four seconds out")
end)

T.test("reporting is charged once per flee episode, not once per call", function()
	boot()
	local em = with_enemy(enemy_manager({ civ_call_police_u1 = 200 }))
	local data = fleeing("civ_call_police_u1")
	for _ = 1, 10 do AC.hesitate_report(data, intent({ report_delay_s = 4 })) end
	T.eq(em._delayed_clbks[1][2], 204, "ten calls add four seconds, not forty")
end)

T.test("no hesitation writes nothing at all", function()
	boot()
	local em = with_enemy(enemy_manager({ civ_call_police_u1 = 200 }))
	AC.hesitate_report(fleeing("civ_call_police_u1"), intent({ report_delay_s = 0 }))
	T.eq(#em.reschedules, 0, "a certain civilian reports on vanilla's own schedule")
end)

--============================================================================
-- lever 4 -- evacuation timing
--============================================================================

T.test("the evacuation shift moves the vanilla check, in either direction", function()
	boot()
	mock.set_time(10)
	local data = mock.logic_data({ key = "u1", internal_data = {} })
	data.run_away_next_chk_t = 100

	AC.shift_evacuation(data, intent({ evac_shift_s = 5 }))
	T.eq(data.run_away_next_chk_t, 105, "a resolute civilian stays longer")

	data.run_away_next_chk_t = 100
	AC.shift_evacuation(data, intent({ evac_shift_s = -5 }))
	T.eq(data.run_away_next_chk_t, 95, "a panicky one leaves sooner")
end)

T.test("evacuation is never pulled into the past", function()
	boot()
	mock.set_time(100)
	local data = mock.logic_data({ key = "u1", internal_data = {} })
	data.run_away_next_chk_t = 101
	AC.shift_evacuation(data, intent({ evac_shift_s = -50 }))
	T.gte(data.run_away_next_chk_t, 100, "a shift can never schedule a check in the past")
end)

T.test("a zero shift writes nothing", function()
	boot()
	local data = mock.logic_data({ key = "u1", internal_data = {} })
	AC.shift_evacuation(data, intent({ evac_shift_s = 0 }))
	T.eq(data.run_away_next_chk_t, nil, "vanilla's own timing is untouched")
end)

--============================================================================
-- lever 5 -- intimidation compliance
--============================================================================

T.test("compliance scales exactly the submission the shout conferred", function()
	boot()
	local my_data = { submission_meter = 0, submission_max = 100 }
	local data = mock.logic_data({ char_tweak = { submission_intimidate = 100 } })

	CI.submission.capture_submission(my_data, data, 1)
	my_data.submission_meter = 100          -- vanilla's shout maxed it, and CLIPPED
	CI.submission.scale_submission(my_data, intent({ compliance_mul = 0.5 }))
	T.eq(my_data.submission_meter, 50, "half the INTENDED gain, not half the clipped one")
end)

T.test("compliance never drives the meter below where it started", function()
	boot()
	local my_data = { submission_meter = 30, submission_max = 100 }
	CI.submission.capture_submission(my_data, mock.logic_data({ char_tweak = { submission_intimidate = 30 } }), 1)
	my_data.submission_meter = 60
	CI.submission.scale_submission(my_data, intent({ compliance_mul = 0.01 }))
	T.gte(my_data.submission_meter, 30, "a shout can never UNDO earlier compliance")
end)

T.test("compliance never exceeds the meter's own ceiling", function()
	boot()
	local my_data = { submission_meter = 0, submission_max = 100 }
	CI.submission.capture_submission(my_data, mock.logic_data({ char_tweak = { submission_intimidate = 100 } }), 1)
	my_data.submission_meter = 100
	CI.submission.scale_submission(my_data, intent({ compliance_mul = 2 }))
	T.lte(my_data.submission_meter, 100, "the vanilla maximum is respected")
end)

T.test("a shout that conferred nothing is left alone", function()
	boot()
	local my_data = { submission_meter = 40, submission_max = 100 }
	CI.submission.capture_submission(my_data, mock.logic_data({ char_tweak = {} }), 1)
	CI.submission.scale_submission(my_data, intent({ compliance_mul = 0.5 }))
	T.eq(my_data.submission_meter, 40, "scaling zero is still zero, and nothing is disturbed")
end)

T.test("an unbracketed scale does nothing rather than guessing", function()
	boot()
	local my_data = { submission_meter = 80, submission_max = 100 }
	CI.submission.scale_submission(my_data, intent({ compliance_mul = 0.5 }))
	T.eq(my_data.submission_meter, 80, "with no captured baseline the meter is untouched")
end)

--============================================================================
-- robustness -- every one of these runs inside engine code
--============================================================================

T.test("no lever can raise, whatever it is handed", function()
	boot()
	with_enemy(enemy_manager({}))
	-- Every entry point that writes to the game, wherever it lives.
	local levers = {
		{ CI.actuator, "hesitate_reaction" },
		{ CI.actuator, "hesitate_report" },
		{ CI.actuator, "shift_evacuation" },
		{ CI.submission, "capture_submission" },
		{ CI.submission, "scale_submission" },
	}
	for _, lever in ipairs(levers) do
		local owner, name = lever[1], lever[2]
		for _, bad in ipairs({ {}, 12, "data" }) do
			T.truthy(pcall(function() owner[name](bad, intent()) end), name .. " raised on " .. type(bad))
		end
		T.truthy(pcall(function() owner[name](nil, nil) end), name .. " raised on nothing")
	end
end)

T.test("a garbage intent can never produce an unfair write", function()
	boot()
	mock.set_time(50)
	local bad = { react_delay_s = -100, report_delay_s = -100, evac_shift_s = 0 / 0,
	              compliance_mul = -5 }
	local em = with_enemy(enemy_manager({ civ_call_police_u1 = 200 }))

	AC.hesitate_report(fleeing("civ_call_police_u1"), bad)
	T.eq(em._delayed_clbks[1][2], 200, "a negative delay never moved the call earlier")

	local my_data = { submission_meter = 0, submission_max = 100 }
	CI.submission.capture_submission(my_data, mock.logic_data({ char_tweak = { submission_intimidate = 100 } }), 1)
	my_data.submission_meter = 100
	CI.submission.scale_submission(my_data, bad)
	T.gte(my_data.submission_meter, 0, "the meter stayed valid")
	T.lte(my_data.submission_meter, 100, "and inside its ceiling")
end)
