-- Enhanced Police AI :: tactical withdrawal
--
-- A squad that has been shot to pieces is worth more alive somewhere else than
-- dead in the doorway. Withdrawal uses vanilla's own retire path, so the only
-- decision here is when -- and the guard rails are that the assault must never
-- evaporate because every squad decided to leave at once.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
	mock.load("core/session.lua")
	mock.load("tactics/regroup.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function squad(id, opts)
	opts = opts or {}
	return {
		id = id,
		unit_count = opts.unit_count or 4,
		objective = opts.objective or { type = "assault_area" },
	}
end

T.test("a squad above the threshold keeps fighting", function()
	local EPA = fresh()
	EPA.session.note_strength(1, 6)
	EPA.session.note_strength(1, 5)

	T.falsy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 4))
end)

T.test("a squad below the threshold withdraws", function()
	local EPA = fresh()
	EPA.session.note_strength(1, 6)
	EPA.session.note_strength(1, 1)

	T.truthy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 4),
		"one survivor out of six is a spent squad")
end)

T.test("the threshold is the configured one", function()
	local EPA = fresh()
	EPA.session.note_strength(1, 10)
	EPA.session.note_strength(1, 4)   -- 40% strength

	EPA.config.set("retire_strength_ratio", 0.3)
	T.falsy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 4),
		"40% is above a 30% threshold")

	EPA.config.set("retire_strength_ratio", 0.5)
	T.truthy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 4),
		"40% is below a 50% threshold")
end)

T.test("relentless holds on longer than restrained before pulling out", function()
	local EPA = fresh()
	EPA.config.apply_preset("relentless")
	local relentless = EPA.config.get("retire_strength_ratio")
	EPA.config.apply_preset("restrained")
	T.lt(relentless, EPA.config.get("retire_strength_ratio"),
		"a relentless force accepts more casualties before withdrawing")
end)

T.test("the last squads standing never withdraw", function()
	local EPA = fresh()
	EPA.session.note_strength(1, 6)
	EPA.session.note_strength(1, 1)

	T.falsy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 2),
		"an assault must not evaporate because its last squads are hurt")
	T.truthy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 5),
		"with the rest of the force still up, a spent squad can go")
end)

T.test("a squad already retiring is not asked to withdraw again", function()
	local EPA = fresh()
	EPA.session.note_strength(1, 6)
	EPA.session.note_strength(1, 1)

	T.falsy(EPA.regroup.should_withdraw(squad(1, { objective = { type = "retire" } }),
		EPA.session, EPA.config, 6))
end)

T.test("withdrawal is off when the subsystem is switched off", function()
	local EPA = fresh()
	EPA.config.set("regroup", false)
	EPA.session.note_strength(1, 6)
	EPA.session.note_strength(1, 1)

	T.falsy(EPA.regroup.should_withdraw(squad(1), EPA.session, EPA.config, 6))
end)

T.test("an unknown or malformed squad never withdraws", function()
	local EPA = fresh()
	T.falsy(EPA.regroup.should_withdraw(nil, EPA.session, EPA.config, 6))
	T.falsy(EPA.regroup.should_withdraw(squad(99), EPA.session, EPA.config, 6),
		"a squad never seen before is at full strength, not spent")
end)
