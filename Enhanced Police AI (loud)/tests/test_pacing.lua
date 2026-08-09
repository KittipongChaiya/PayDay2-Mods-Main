-- Enhanced Police AI :: assault pacing
--
-- Pacing here means synchronisation, not throttling. Its job is to make converging
-- manoeuvres arrive together instead of trickling in one squad at a time. These
-- tests pin that, and pin the one hard boundary: the dwell the mod asks for never
-- goes below vanilla's own fastest threshold (groupaistatebesiege.lua:3073), so
-- squads move decisively but never faster than the game itself allows.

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
	mock.load("tactics/pacing.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

T.test("the required dwell never goes below vanilla's own fastest threshold", function()
	local EPA = fresh()
	local P = EPA.pacing

	EPA.config.set("aggression", 1)
	T.lte(P.VANILLA_MIN_DWELL, P.required_dwell(EPA.config, EPA.session),
		"even at maximum aggression the mod stays inside vanilla's range")
end)

T.test("the required dwell never exceeds vanilla's own patient threshold", function()
	local EPA = fresh()
	local P = EPA.pacing

	EPA.config.set("aggression", 0)
	T.lte(P.required_dwell(EPA.config, EPA.session), P.VANILLA_MAX_DWELL,
		"and at minimum aggression it is no slower than vanilla's own patience")
end)

T.test("more aggression means a shorter wait before committing", function()
	local EPA = fresh()
	EPA.config.set("aggression", 0.1)
	local patient = EPA.pacing.required_dwell(EPA.config, EPA.session)
	EPA.config.set("aggression", 0.9)
	T.lt(EPA.pacing.required_dwell(EPA.config, EPA.session), patient)
end)


T.test("a squad that has been in place long enough may commit", function()
	local EPA = fresh()
	local dwell = EPA.pacing.required_dwell(EPA.config, EPA.session)

	T.truthy(EPA.pacing.may_commit({ in_place_t = 100 - dwell - 1 }, { t = 100 }, EPA.config, EPA.session))
	T.falsy(EPA.pacing.may_commit({ in_place_t = 100 }, { t = 100 }, EPA.config, EPA.session),
		"a squad that just arrived has not settled yet")
end)

T.test("a squad that has never been in place may not commit", function()
	local EPA = fresh()
	T.falsy(EPA.pacing.may_commit({ in_place_t = nil }, { t = 100 }, EPA.config, EPA.session),
		"a squad still moving is not waiting for permission to move")
end)






T.test("pacing does not mutate what it is given", function()
	local EPA = fresh()
	local group = { in_place_t = 90 }
	local snap = { t = 100 }
	local before_group, before_snap = mock.deep_copy(group), mock.deep_copy(snap)

	EPA.pacing.may_commit(group, snap, EPA.config, EPA.session)
	EPA.pacing.required_dwell(EPA.config, EPA.session)

	T.deep_eq(group, before_group)
	T.deep_eq(snap, before_snap)
end)

--============================================================================
-- The back-date, against vanilla's own threshold
--============================================================================
-- The first version wrote t-(required_dwell+1). required_dwell tops out at 15, so
-- the write never cleared vanilla's `> 15` test at groupaistatebesiege.lua:3116 --
-- and when a squad had genuinely held longer, it moved the dwell FORWARD and
-- cancelled the charge branch at :3073 that was about to fire.

T.test("the back-date clears vanilla's own push threshold", function()
	local EPA = fresh()
	local P = EPA.pacing

	for _, aggression in ipairs({ 0, 0.5, 1 }) do
		EPA.config.set("aggression", aggression)
		local t = 500
		local written = P.commit_in_place_t(t, nil, EPA.config, EPA.session)
		T.lt(P.VANILLA_PUSH_DWELL, t - written,
			"at aggression " .. aggression .. " the write must satisfy `> 15`")
	end
end)

T.test("the back-date stays inside its domain", function()
	local EPA = fresh()
	local P = EPA.pacing
	local t = 500
	local written = P.commit_in_place_t(t, nil, EPA.config, EPA.session)

	T.lte(written, t, "never in the future")
	T.lte(t - P.MAX_BACKDATE, written, "never further back than the domain allows")
end)

T.test("a squad that already satisfies vanilla is left alone", function()
	local EPA = fresh()
	local P = EPA.pacing

	-- Held for 60 seconds: every vanilla threshold is already met, and shortening
	-- its dwell would cancel the charge branch rather than enable anything.
	T.eq(P.commit_in_place_t(500, 440, EPA.config, EPA.session), nil,
		"nothing is written when the squad is already past the threshold")
end)

T.test("the back-date only ever moves the dwell backwards", function()
	local EPA = fresh()
	local P = EPA.pacing

	for _, current in ipairs({ 499, 495, 484, 470, 400 }) do
		local written = P.commit_in_place_t(500, current, EPA.config, EPA.session)
		if written ~= nil then
			T.lte(written, current, "a write may only lengthen a squad's dwell")
		end
	end
end)
