-- Enhanced Police AI :: per-heist and per-assault state
--
-- Everything the mod remembers lives here, and all of it is scoped: a heist must
-- not inherit the previous heist's ledger, and an assault must not inherit the
-- previous assault's adaptation. Leaking either way is invisible in play and
-- produces behaviour nobody can reproduce.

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
	local S = _G.EnhancedPoliceAI.session
	S.reset_session()
	return S
end

T.test("a fresh session starts dormant with no history", function()
	local S = fresh()
	T.falsy(S.active, "not active until the gate says so")
	T.eq(S.assault_number, 0)
	T.eq(S.cycle, 0)
	T.eq(next(S.attrition), nil, "no squads tracked")
end)

T.test("starting an assault clears the previous assault's grenade window", function()
	local S = fresh()
	S.begin_assault(1)
	S.grenade_window_t = 50

	S.begin_assault(2)

	T.eq(S.assault_number, 2)
	T.eq(S.grenade_window_t, nil, "the grenade window does not survive into the next assault")
end)

T.test("ending the session clears everything an assault accumulated", function()
	local S = fresh()
	S.begin_assault(3)
	S.attrition[4] = { initial = 6, current = 2 }
	S.active = true

	S.reset_session()

	T.falsy(S.active)
	T.eq(S.assault_number, 0)
	T.eq(next(S.attrition), nil, "squad strength history does not cross heists")
end)

T.test("cycles are counted and timestamped", function()
	local S = fresh()
	S.begin_assault(1)
	S.begin_cycle(10)
	S.begin_cycle(12)

	T.eq(S.cycle, 2, "cycles are counted")
	T.eq(S.cycle_t, 12, "the cycle timestamp is recorded")
end)

T.test("squad strength is recorded on first sight and decays with losses", function()
	local S = fresh()
	S.begin_assault(1)

	S.note_strength(5, 6)
	T.eq(S.strength_ratio(5), 1, "a fresh squad is at full strength")

	S.note_strength(5, 3)
	T.near(S.strength_ratio(5), 0.5, 1e-9, "the initial count is the denominator, not the latest")

	S.note_strength(5, 0)
	T.eq(S.strength_ratio(5), 0)
end)

T.test("a squad that reinforces above its first sighting never exceeds full strength", function()
	local S = fresh()
	S.begin_assault(1)
	S.note_strength(2, 4)
	S.note_strength(2, 9)
	T.eq(S.strength_ratio(2), 1, "the ratio is a fraction of strength, and saturates at 1")
end)

T.test("an unknown squad reports full strength rather than nil", function()
	local S = fresh()
	T.eq(S.strength_ratio(99), 1, "an unseen squad is not treated as spent")
end)

T.test("forgetting a squad removes it from attrition tracking", function()
	local S = fresh()
	S.note_strength(8, 4)
	S.forget_group(8)
	T.eq(S.attrition[8], nil)
	T.eq(S.strength_ratio(8), 1)
end)

T.test("the fault fuse blows after repeated faults in one subsystem", function()
	local S = fresh()
	T.falsy(S.is_fused("shaping"))

	for _ = 1, S.FAULT_LIMIT - 1 do S.note_fault("shaping") end
	T.falsy(S.is_fused("shaping"), "the fuse tolerates faults below the limit")

	S.note_fault("shaping")
	T.truthy(S.is_fused("shaping"), "the fuse blows at the limit")
	T.falsy(S.is_fused("snapshot"), "and only for the subsystem that faulted")
end)

T.test("a successful cycle clears a subsystem's fault count", function()
	local S = fresh()
	S.note_fault("shaping")
	S.note_fault("shaping")
	S.note_success("shaping")
	T.eq(S.faults.shaping, 0, "isolated faults do not accumulate towards the fuse")
end)

T.test("a blown fuse stays blown for the rest of the session", function()
	local S = fresh()
	for _ = 1, S.FAULT_LIMIT do S.note_fault("shaping") end
	S.note_success("shaping")
	T.truthy(S.is_fused("shaping"), "success does not un-blow a fuse")

	S.begin_assault(2)
	T.truthy(S.is_fused("shaping"), "nor does a new assault")

	S.reset_session()
	T.falsy(S.is_fused("shaping"), "only a new heist clears it")
end)

