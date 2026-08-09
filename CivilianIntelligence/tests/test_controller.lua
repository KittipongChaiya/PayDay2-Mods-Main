-- Civilian Intelligence :: orchestration
--
-- Ties perception to the cognitive model. Every hook body in runtime/hooks.lua is a
-- one-line call into this module, so the logic is testable without a hook system and
-- the hook file stays a plain wiring list.
--
-- The gate is the important part. There are several reasons the mod must stand down
-- -- switched off, a client, a mission-owned civilian, an exhausted frame budget --
-- and every one of them has to produce EXACTLY vanilla, not nearly vanilla. So they
-- all funnel through one place and one return value: the identity intent.

local T = _G.__CI_T
local mock = _G.__CI_mock

local CI

-- A fully loaded mod against engine stand-ins, fresh for each group of tests.
local function boot(opts)
	opts = opts or {}
	mock.install_engine({ is_server = opts.is_server, time = opts.time })
	CI = mock.fresh_ci()
	for _, m in ipairs({
		"log.lua", "core/util.lua", "config.lua", "config/profiles.lua", "core/rng.lua",
		"core/capabilities.lua", "core/budget.lua",
		"mind/memory.lua", "mind/persona.lua", "mind/appraisal.lua", "mind/decide.lua",
		"runtime/percept.lua", "runtime/registry.lua", "runtime/controller.lua",
	}) do mock.load(m) end
	CI.config.reset()
	_G.managers = { groupai = { state = function() return opts.state or mock.group_ai_state({}) end } }
	CI.controller.on_simulation_started()
	return CI.controller
end

-- A source unit distinct from the receiving civilian: percept rejects
-- self-generated alerts, and second-hand channels require an attributable source.
local SOURCE = { _dead = false }

local function shout(CT, data, kind, pos)
	CT.on_alert(data, mock.alert(kind or "bullet", pos or { 1, 2, 3 }, SOURCE))
end

--============================================================================
-- observation
--============================================================================

T.test("an alert a civilian heard becomes a memory", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data)
	local entry = CI.registry.get("u1")
	T.neq(entry, nil, "the civilian is now known")
	T.gt(CI.memory.value(entry.mem, "gunfire", 0, 25), 0, "and remembers the shot")
end)

T.test("repeated alerts build belief", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data)
	local one = CI.controller.intent_for(data)
	for _ = 1, 6 do shout(CT, data) end
	local many = CI.controller.intent_for(data)
	T.lt(many.report_delay_s, one.report_delay_s,
		"a civilian who has heard a lot hesitates less than one who heard once")
end)

T.test("an alert that carries no evidence creates nothing", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data, "footstep")
	T.eq(CI.registry.get("u1"), nil, "a footstep does not make a civilian suspicious")
end)

T.test("a threat position is remembered only when the alert carried one", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	local pos = { 9, 9, 9 }
	shout(CT, data, "bullet", pos)
	local remembered = CI.registry.get("u1").mem.threat_pos
	T.eq(remembered[1], 9, "the epicentre is what is remembered")
	T.neq(remembered, pos, "as a copy, not as the engine's live vector")

	local data2 = mock.logic_data({ key = "u2" })
	CT.on_alert(data2, { "bullet", nil, 200, 0, SOURCE })
	T.eq(CI.registry.get("u2").mem.threat_pos, nil, "and nothing is invented when it is absent")
end)

T.test("a verified sighting from the detection pass becomes a memory", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1", attention_obj = mock.attention({ reaction = 6 }) })
	CT.on_detection(data)
	T.gt(CI.memory.value(CI.registry.get("u1").mem, "sight", 0, 25), 0, "the sighting is recorded")
end)

T.test("an unverified detection is never recorded", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1", attention_obj = mock.attention({ verified = false }) })
	CT.on_detection(data)
	T.eq(CI.registry.get("u1"), nil, "a suspicion the engine has not confirmed is not knowledge")
end)

--============================================================================
-- the gate -- every stand-down produces exactly vanilla
--============================================================================

T.test("with the mod switched off nothing is observed and nothing is decided", function()
	local CT = boot()
	CI.config.set("enabled", false)
	local data = mock.logic_data({ key = "u1" })
	for _ = 1, 10 do shout(CT, data) end
	T.eq(CI.registry.get("u1"), nil, "no memory was formed")

	local intent = CT.intent_for(data)
	T.eq(intent.react_delay_s, 0, "and the intent is exactly vanilla")
	T.eq(intent.report_delay_s, 0, "in every field")
	T.eq(intent.compliance_mul, 1, "including compliance")
end)

T.test("a client does no work at all", function()
	-- Civilian brains only run on the host, but the gate is explicit rather than
	-- assumed: another mod could run this code anywhere.
	local CT = boot({ is_server = false })
	local data = mock.logic_data({ key = "u1" })
	for _ = 1, 10 do shout(CT, data) end
	T.eq(CI.registry.get("u1"), nil, "a client forms no memories")
	T.eq(CT.intent_for(data).report_delay_s, 0, "and reaches no decisions")
end)

T.test("a mission-owned civilian is never reasoned about", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1", char_tweak = { ignores_aggression = true } })
	for _ = 1, 10 do shout(CT, data) end
	T.eq(CI.registry.get("u1"), nil, "no memory was formed")
	T.eq(CT.intent_for(data).report_delay_s, 0, "and its behaviour is untouched")
end)

T.test("an exhausted frame budget falls back to vanilla for the rest of the frame", function()
	local CT = boot()
	CI.config.set("max_events_per_frame", 2)
	CI.budget.reset(2)
	mock.set_time(5)

	for i = 1, 20 do shout(CT, mock.logic_data({ key = "u" .. i })) end
	T.lte(CI.registry.count(), 2, "only the budgeted civilians were processed")
	T.gt(CI.budget.overruns(), 0, "and the overrun was recorded")

	mock.set_time(6)
	shout(CT, mock.logic_data({ key = "next_frame" }))
	T.neq(CI.registry.get("next_frame"), nil, "the next frame works normally again")
end)

T.test("a civilian with no memory gets the vanilla intent", function()
	local CT = boot()
	local intent = CT.intent_for(mock.logic_data({ key = "never_seen" }))
	T.eq(intent.react_delay_s, 0, "nothing perceived means nothing to adjust")
	T.eq(intent.report_delay_s, 0, "in either lever")
end)

--============================================================================
-- the decision path
--============================================================================

T.test("a civilian who heard one distant thing hesitates", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data, "vo_distress")
	local intent = CT.intent_for(data)
	T.gt(intent.report_delay_s, 0, "second-hand panic alone is not enough to be sure")
	T.lte(intent.report_delay_s, CI.config.get("report_delay_max_s"), "but the pause is capped")
end)

T.test("a civilian in an open firefight does not hesitate at all", function()
	local CT = boot({ state = mock.group_ai_state({ weapons_hot = true }) })
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data, "vo_distress")
	local intent = CT.intent_for(data)
	T.eq(intent.report_delay_s, 0, "nobody needs convincing once the shooting starts")
end)

T.test("two civilians hearing the same thing do not react identically", function()
	local CT = boot()
	local differ = false
	for i = 1, 40 do
		local data = mock.logic_data({ key = "u" .. i })
		shout(CT, data, "vo_distress")
		if CT.intent_for(data).report_delay_s ~= CT.intent_for(mock.logic_data({ key = "u1" })).report_delay_s then
			differ = true
		end
	end
	T.truthy(differ, "personality must show in the timing")
end)

--============================================================================
-- lifecycle
--============================================================================

T.test("a heist starting clears everything the last one left", function()
	local CT = boot()
	shout(CT, mock.logic_data({ key = "u1" }))
	T.gt(CI.registry.count(), 0, "there is state to clear")
	CT.on_simulation_started()
	T.eq(CI.registry.count(), 0, "the registry is empty")
	T.eq(CI.persona.count(), 0, "and so is the persona cache")
end)

T.test("a heist ending releases everything", function()
	local CT = boot()
	local data = mock.logic_data({ key = "u1" })
	shout(CT, data)
	CT.intent_for(data)
	CT.on_simulation_ended()
	T.eq(CI.registry.count(), 0, "no civilian memory survives the heist")
	T.eq(CI.persona.count(), 0, "no personality does either")
end)

T.test("the generator is seeded per heist, so a run is reproducible", function()
	_G.Global = { level_data = { level_id = "branchbank" } }
	local CT = boot()
	CT.on_simulation_started()
	T.truthy(CI.rng.seeded, "the generator is seeded from the level")
end)

T.test("an unknown heist still gets a reproducible generator", function()
	_G.Global = {}
	local CT = boot()
	local ok = pcall(function() CT.on_simulation_started() end)
	T.truthy(ok, "a level the mod cannot name must not break seeding")
	T.truthy(CI.rng.seeded, "and a fallback seed is still applied")
end)

--============================================================================
-- robustness -- these bodies run inside engine code
--============================================================================

T.test("no observation path can raise, whatever it is handed", function()
	local CT = boot()
	for _, bad in ipairs({ {}, { key = "x" }, 12, "data" }) do
		T.truthy(pcall(function() CT.on_alert(bad, mock.alert("bullet")) end), "on_alert raised")
		T.truthy(pcall(function() CT.on_detection(bad) end), "on_detection raised")
		T.truthy(pcall(function() CT.intent_for(bad) end), "intent_for raised")
	end
	T.truthy(pcall(function() CT.on_alert(nil, nil) end), "on_alert raised on nothing")
	T.truthy(pcall(function() CT.on_detection(nil) end), "on_detection raised on nothing")
end)

T.test("intent_for always returns a complete, usable intent", function()
	local CT = boot()
	for _, bad in ipairs({ {}, 12, "data" }) do
		local intent = CT.intent_for(bad)
		T.eq(type(intent), "table", "an intent is always returned")
		T.gte(intent.react_delay_s, 0, "and it is always fair")
		T.gt(intent.compliance_mul, 0, "and always usable")
	end
end)

T.test("the registry is bounded across a long heist", function()
	-- Amortised cleanup is the only thing standing between the mod and a slow leak.
	local CT = boot()
	for i = 1, 600 do
		mock.set_time(i)
		shout(CT, mock.logic_data({ key = "u" .. i }))
	end
	mock.set_time(100000)
	for i = 1, 800 do shout(CT, mock.logic_data({ key = "late" .. i })) end
	T.lt(CI.registry.count(), 900, "old civilians are released as new ones arrive")
end)
