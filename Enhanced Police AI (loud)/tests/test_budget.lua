-- Enhanced Police AI :: I9 -- the performance budget
--
-- The analysis runs inside the AI director's own tick, which is engine code on the
-- main thread. On a map that is far busier than expected the correct behaviour is
-- to do less, and past a point to do nothing at all -- vanilla behaviour is always
-- available and always correct, so there is never a reason to blow a frame for it.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({ "log.lua", "core/util.lua", "config.lua", "core/budget.lua" }) do
		mock.load(m)
	end
	_G.EnhancedPoliceAI.config.reset()
	return _G.EnhancedPoliceAI
end

local function snap(groups_total, truncated)
	return {
		truncated = truncated or nil,
		counts = { groups_total = groups_total, criminals_total = 4, areas = 10 },
		group_order = {}, groups = {},
	}
end

T.test("an ordinary battlefield runs the full analysis", function()
	local EPA = fresh()
	T.eq(EPA.budget.tier(snap(6), EPA.config), EPA.budget.TIER.FULL)
end)

T.test("a capture that hit its cap runs a reduced analysis", function()
	local EPA = fresh()
	T.eq(EPA.budget.tier(snap(30, true), EPA.config), EPA.budget.TIER.REDUCED,
		"a partial picture is not a good enough basis for choosing flanking axes")
end)

T.test("a battlefield far past the budget stands down to vanilla", function()
	local EPA = fresh()
	EPA.config.set("budget_groups", 8)
	T.eq(EPA.budget.tier(snap(8 * EPA.budget.OVERLOAD_FACTOR + 1, true), EPA.config),
		EPA.budget.TIER.VANILLA)
end)

T.test("the overload threshold follows the configured budget", function()
	local EPA = fresh()
	EPA.config.set("budget_groups", 64)
	T.neq(EPA.budget.tier(snap(40, true), EPA.config), EPA.budget.TIER.VANILLA,
		"forty squads is not an overload when the budget is sixty-four")
end)

T.test("a reduced tier withdraws the analysis that needs a full picture", function()
	local EPA = fresh()
	local view = EPA.budget.degrade(EPA.config, EPA.budget.TIER.REDUCED)

	T.eq(view.get("breaching"), false, "judging a stall needs the whole battlefield")
	T.eq(view.get("coordination"), true, "but fixing and assaulting still work")
	T.eq(view.get("aggression"), EPA.config.get("aggression"), "everything else is unchanged")
end)

T.test("the full tier is the real config, not a copy", function()
	local EPA = fresh()
	T.eq(EPA.budget.degrade(EPA.config, EPA.budget.TIER.FULL), EPA.config,
		"the common case costs nothing")
end)

T.test("a degraded view does not let a write through to the real settings", function()
	local EPA = fresh()
	local view = EPA.budget.degrade(EPA.config, EPA.budget.TIER.REDUCED)

	view.set("breaching", true)

	T.eq(EPA.config.get("breaching"), true, "the user's setting is untouched")
	T.eq(view.get("breaching"), false, "and the degradation still holds")
end)

T.test("a missing or malformed snapshot stands down rather than guessing", function()
	local EPA = fresh()
	T.eq(EPA.budget.tier(nil, EPA.config), EPA.budget.TIER.VANILLA)
	T.eq(EPA.budget.tier({}, EPA.config), EPA.budget.TIER.VANILLA)
end)

T.test("every tier is a declared one", function()
	local EPA = fresh()
	for _, s in ipairs({ snap(2), snap(30, true), snap(500, true) }) do
		T.truthy(EPA.budget.TIER_NAMES[EPA.budget.tier(s, EPA.config)])
	end
end)
