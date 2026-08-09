-- Enhanced Police AI :: I7 -- clone on write
--
-- A unit's tactics list is not the unit's: vanilla hands out the *same* array from
-- tweak_data.group_ai._tactics to every squad of that type. Editing it in place
-- would silently retune every SWAT squad in the game, for the rest of the session,
-- including ones this mod never looked at. Every edit therefore goes to a private
-- copy first.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({ "log.lua", "core/util.lua", "config.lua", "core/session.lua",
		"runtime/tactics_map.lua" }) do mock.load(m) end
	_G.EnhancedPoliceAI.config.reset()
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

-- Two squads sharing one tactics array, exactly as vanilla assigns them.
local function shared_squads()
	local shared = { "ranged_fire", "provide_coverfire", "flank" }
	local map = { ranged_fire = true, provide_coverfire = true, flank = true }
	local a = mock.cop("a", { rank = 2, tactics = shared, tactics_map = map })
	local b = mock.cop("b", { rank = 2, tactics = shared, tactics_map = map })
	return a, b, shared, map
end

T.test("denying a tactic does not touch the shared array", function()
	local EPA = fresh()
	local a, b, shared = shared_squads()

	EPA.tactics_map.deny(a, { "flank" }, EPA.session)

	T.deep_eq(shared, { "ranged_fire", "provide_coverfire", "flank" },
		"the tweak-data array every squad of this type shares is unchanged")
	T.deep_eq(b.tactics, { "ranged_fire", "provide_coverfire", "flank" },
		"and the other squad still has its flank")
end)

T.test("the edited unit gets its own array", function()
	local EPA = fresh()
	local a, _, shared = shared_squads()

	EPA.tactics_map.deny(a, { "flank" }, EPA.session)

	T.neq(a.tactics, shared, "the unit now holds a private copy")
	T.deep_eq(a.tactics, { "ranged_fire", "provide_coverfire" })
	T.falsy(a.tactics_map.flank, "and its lookup map agrees")
	T.truthy(a.tactics_map.ranged_fire)
end)

T.test("the lookup map is private too", function()
	local EPA = fresh()
	local a, b, _, shared_map = shared_squads()

	EPA.tactics_map.deny(a, { "flank" }, EPA.session)

	T.truthy(shared_map.flank, "the shared map is unchanged")
	T.truthy(b.tactics_map.flank, "and the other squad's lookup still finds flank")
end)

T.test("denying a tactic the unit does not have changes nothing", function()
	local EPA = fresh()
	local a = shared_squads()

	EPA.tactics_map.deny(a, { "smoke_grenade" }, EPA.session)

	T.deep_eq(a.tactics, { "ranged_fire", "provide_coverfire", "flank" })
end)

T.test("a unit is only cloned once however often it is edited", function()
	local EPA = fresh()
	local a = shared_squads()

	EPA.tactics_map.deny(a, { "flank" }, EPA.session)
	local private = a.tactics
	EPA.tactics_map.deny(a, { "ranged_fire" }, EPA.session)

	T.eq(a.tactics, private, "the same private array is edited again")
	T.deep_eq(a.tactics, { "provide_coverfire" })
end)

T.test("restoring puts the original shared array back", function()
	local EPA = fresh()
	local a, _, shared, shared_map = shared_squads()

	EPA.tactics_map.deny(a, { "flank", "ranged_fire" }, EPA.session)
	EPA.tactics_map.restore_all(EPA.session)

	T.eq(a.tactics, shared, "the unit points at the shared array again")
	T.eq(a.tactics_map, shared_map, "and at the shared map")
end)

T.test("restoring is safe to call when nothing was ever edited", function()
	local EPA = fresh()
	T.eq(EPA.tactics_map.restore_all(EPA.session), 0)
end)

T.test("a unit with no tactics at all is left alone", function()
	local EPA = fresh()
	local bare = mock.cop("bare")

	EPA.tactics_map.deny(bare, { "flank" }, EPA.session)

	T.eq(bare.tactics, nil, "nothing is invented for a unit vanilla gave nothing")
end)

T.test("a malformed unit or denial list is a no-op", function()
	local EPA = fresh()
	local a = shared_squads()

	EPA.tactics_map.deny(nil, { "flank" }, EPA.session)
	EPA.tactics_map.deny(a, nil, EPA.session)
	EPA.tactics_map.deny(a, {}, EPA.session)

	T.deep_eq(a.tactics, { "ranged_fire", "provide_coverfire", "flank" })
end)
