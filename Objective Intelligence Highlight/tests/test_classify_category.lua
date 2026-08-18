-- Objective Intelligence Highlight :: category resolution

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("classify/interaction.lua")
	mock.load("classify/category.lua")
	return OIH
end

local function active_set(...)
	local ids = {}
	for _, id in ipairs({ ... }) do ids[id] = true end
	return function(id) return ids[id] == true end
end

T.test("a chain that ends the heist is an escape target", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = false,
		kinds = { mission_end = true, objective = true },
		objectives = { obj_escape = "complete" },
		is_active = active_set("obj_escape"),
	})
	T.eq(category, OIH.const.CATEGORY.ESCAPE, "escape outranks an active objective")
end)

T.test("a pickup is a collectible even when it advances an objective", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = true,
		kinds = { objective = true, equipment = true },
		objectives = { obj_a = "activate" },
		is_active = active_set("obj_a"),
	})
	T.eq(category, OIH.const.CATEGORY.COLLECTIBLE, "the item's own colour is the useful one")
end)

T.test("a chain reaching a currently active objective is primary", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = false,
		kinds = { objective = true },
		objectives = { obj_hack = "complete" },
		is_active = active_set("obj_hack"),
	})
	T.eq(category, OIH.const.CATEGORY.PRIMARY, "this is what the HUD is asking for")
end)

T.test("a chain reaching a non-active objective is secondary", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = false,
		kinds = { objective = true },
		objectives = { obj_later = "activate" },
		is_active = active_set("obj_now"),
	})
	T.eq(category, OIH.const.CATEGORY.SECONDARY, "advances the heist without being the current task")
end)

T.test("one active objective among several makes the target primary", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = false,
		kinds = { objective = true },
		objectives = { obj_a = "complete", obj_b = "activate", obj_c = "remove" },
		is_active = active_set("obj_b"),
	})
	T.eq(category, OIH.const.CATEGORY.PRIMARY, "any active hit promotes the target")
end)

T.test("a waypoint target with no objective element is secondary", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		is_pickup = false,
		kinds = { waypoint = true },
		is_active = active_set(),
	})
	T.eq(category, OIH.const.CATEGORY.SECONDARY, "the mission is pointing at it")
end)

T.test("a payout-only chain is optional", function()
	local OIH = fresh()
	local CAT = OIH.const.CATEGORY
	T.eq(OIH.classify_category.resolve({ kinds = { loot = true } }), CAT.OPTIONAL, "loot")
	T.eq(OIH.classify_category.resolve({ kinds = { achievement = true } }), CAT.OPTIONAL, "achievement")
	T.eq(OIH.classify_category.resolve({ kinds = { value = true } }), CAT.OPTIONAL, "xp or money")
end)

T.test("completed outranks everything", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		completed = true,
		is_pickup = true,
		kinds = { mission_end = true, objective = true },
		objectives = { obj_a = "activate" },
		is_active = active_set("obj_a"),
	})
	T.eq(category, OIH.const.CATEGORY.COMPLETED, "used targets read as used")
end)

T.test("an unclassifiable interaction returns nil rather than a guess", function()
	local OIH = fresh()
	T.eq(OIH.classify_category.resolve({ is_pickup = false, kinds = {} }), nil,
		"no generic signal means no highlight")
	T.eq(OIH.classify_category.resolve({ is_pickup = false, kinds = { objective = false } }), nil,
		"a use-site with no significant chain is left alone")
end)

T.test("malformed context is handled without raising", function()
	local OIH = fresh()
	T.eq(OIH.classify_category.resolve(nil), nil, "nil context")
	T.eq(OIH.classify_category.resolve("nonsense"), nil, "wrong type")
	T.eq(OIH.classify_category.resolve({ kinds = "not a table" }), nil, "malformed kinds")
end)

T.test("a failing is_active probe degrades to secondary instead of raising", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		kinds = { objective = true },
		objectives = { obj_a = "activate" },
		is_active = function() error("probe exploded") end,
	})
	T.eq(category, OIH.const.CATEGORY.SECONDARY, "still classified, just not promoted")
end)

T.test("a missing is_active probe degrades to secondary", function()
	local OIH = fresh()
	local category = OIH.classify_category.resolve({
		kinds = { objective = true },
		objectives = { obj_a = "activate" },
	})
	T.eq(category, OIH.const.CATEGORY.SECONDARY, "cannot promote without the objective mirror")
end)

T.test("the precedence order is total, so a target is never two colours", function()
	local OIH = fresh()
	local CAT = OIH.const.CATEGORY
	-- Every signal at once. The answer must be the single highest-precedence one,
	-- and must not depend on table iteration order.
	local ctx = {
		is_pickup = true,
		kinds = { mission_end = true, objective = true, waypoint = true, loot = true },
		objectives = { obj_a = "activate" },
		is_active = active_set("obj_a"),
	}
	for _ = 1, 5 do
		T.eq(OIH.classify_category.resolve(ctx), CAT.ESCAPE, "escape wins, every time")
	end

	ctx.completed = true
	T.eq(OIH.classify_category.resolve(ctx), CAT.COMPLETED, "completed outranks even escape")
end)
