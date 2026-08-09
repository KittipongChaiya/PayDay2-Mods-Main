-- Enhanced Police AI :: squad roles
--
-- A role is what a squad IS, derived from the tactics vanilla gave it at spawn
-- (groupaitweakdata.lua:1342). What it is TOLD TO DO is a job, decided later by
-- coordination. Keeping those apart is what stops the mod from ordering a shield
-- wall to flank.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("tactics/roles.lua")
	return _G.EnhancedPoliceAI.roles
end

-- A squad snapshot carrying exactly the vanilla tactics list named.
local function squad(tactics, opts)
	opts = opts or {}
	local map = {}
	for _, name in ipairs(tactics) do map[name] = true end
	return {
		id = opts.id or 1,
		tactics = tactics,
		tactics_map = map,
		unit_count = opts.unit_count or 4,
	}
end

-- The real vanilla tactic sets, verbatim from groupaitweakdata.lua.
local VANILLA = {
	swat_rifle = { "ranged_fire", "provide_coverfire", "provide_support" },
	swat_rifle_flank = { "ranged_fire", "provide_coverfire", "provide_support", "flank", "flash_grenade" },
	swat_shotgun_rush = { "charge", "provide_coverfire", "provide_support", "deathguard", "flash_grenade" },
	swat_shotgun_flank = { "charge", "provide_coverfire", "provide_support", "flank", "deathguard", "flash_grenade" },
	shield_wall = { "shield", "ranged_fire", "provide_support", "murder", "deathguard" },
	shield_support_charge = { "shield_cover", "charge", "provide_coverfire", "flash_grenade" },
	tazer_flanking = { "flank", "charge", "provide_coverfire", "smoke_grenade", "murder" },
	tank_rush = { "charge", "provide_coverfire", "murder" },
	spooc = { "charge", "shield_cover", "smoke_grenade" },
}

T.test("a shield wall anchors", function()
	local R = fresh()
	T.eq(R.classify(squad(VANILLA.shield_wall)).role, R.ROLE.ANCHOR)
end)

T.test("a rifle squad is a base of fire", function()
	local R = fresh()
	T.eq(R.classify(squad(VANILLA.swat_rifle)).role, R.ROLE.BASE_OF_FIRE)
end)

T.test("a heavy charging squad is a breacher", function()
	local R = fresh()
	T.eq(R.classify(squad(VANILLA.tank_rush)).role, R.ROLE.BREACHER,
		"charge plus murder is the unit that forces an entry")
end)

T.test("a shotgun rush squad is an assault element", function()
	local R = fresh()
	T.eq(R.classify(squad(VANILLA.swat_shotgun_rush)).role, R.ROLE.ASSAULT)
end)

T.test("a tazer that flanks and charges is a flanker", function()
	local R = fresh()
	T.eq(R.classify(squad(VANILLA.tazer_flanking)).role, R.ROLE.FLANKER)
end)

T.test("a squad with no tactics at all falls back to support", function()
	local R = fresh()
	local caps = R.classify(squad({}))
	T.eq(caps.role, R.ROLE.SUPPORT, "an unknown or modded unit is never given a job it cannot do")
	T.falsy(caps.can_flank)
	T.falsy(caps.can_charge)
end)

T.test("classifying nothing is a support squad, not a crash", function()
	local R = fresh()
	T.eq(R.classify(nil).role, R.ROLE.SUPPORT)
	T.eq(R.classify({}).role, R.ROLE.SUPPORT)
end)

T.test("capabilities are reported independently of the role", function()
	local R = fresh()

	-- A rifle squad that can flank is still a base of fire by role, but the
	-- coordinator needs to know it *can* be sent wide.
	local caps = R.classify(squad(VANILLA.swat_rifle_flank))
	T.eq(caps.role, R.ROLE.BASE_OF_FIRE)
	T.truthy(caps.can_flank, "and it is capable of flanking")
	T.truthy(caps.can_coverfire)
	T.truthy(caps.can_suppress, "it carries flashbangs")
	T.falsy(caps.can_charge)
end)

T.test("suppression capability comes from carrying either grenade", function()
	local R = fresh()
	T.truthy(R.classify(squad({ "smoke_grenade" })).can_suppress)
	T.truthy(R.classify(squad({ "flash_grenade" })).can_suppress)
	T.falsy(R.classify(squad({ "ranged_fire" })).can_suppress)
end)

T.test("holding ground is a shield capability", function()
	local R = fresh()
	T.truthy(R.classify(squad(VANILLA.shield_wall)).can_hold)
	T.truthy(R.classify(squad(VANILLA.shield_support_charge)).can_hold,
		"a shield-cover squad can also hold")
	T.falsy(R.classify(squad(VANILLA.swat_rifle)).can_hold)
end)

T.test("deathguard capability is reported for target priority", function()
	local R = fresh()
	T.truthy(R.classify(squad(VANILLA.swat_shotgun_rush)).can_deathguard)
	T.falsy(R.classify(squad(VANILLA.swat_rifle)).can_deathguard)
end)

T.test("every vanilla tactic set classifies to a real role", function()
	local R = fresh()
	for name, tactics in pairs(VANILLA) do
		local caps = R.classify(squad(tactics))
		T.truthy(caps.role, name .. " has a role")
		T.truthy(R.ROLE_NAMES[caps.role], name .. " classified to a declared role: " .. tostring(caps.role))
	end
end)

T.test("classification is a pure function of the tactics", function()
	local R = fresh()
	local s = squad(VANILLA.tazer_flanking)
	local before = mock.deep_copy(s)

	local a = R.classify(s)
	local b = R.classify(s)

	T.deep_eq(s, before, "classifying does not mutate the squad snapshot")
	T.deep_eq(a, b, "and gives the same answer every time")
end)
