-- Objective Intelligence Highlight :: tracked target set

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("registry.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.registry:reset()
	mock.clear_log()
	return OIH
end

local function target(key, category, render, pos_key)
	return { key = key, category = category or "primary", render = render or "contour", pos_key = pos_key }
end

T.test("the first apply reports everything as added", function()
	local OIH = fresh()
	local delta = OIH.registry:apply({ a = target("a"), b = target("b") })
	T.eq(#delta.added, 2, "both added")
	T.eq(#delta.removed, 0, "nothing removed")
	T.eq(#delta.changed, 0, "nothing changed")
	T.eq(OIH.registry:count(), 2, "both tracked")
end)

T.test("an unchanged apply produces no deltas", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a") })
	local delta = OIH.registry:apply({ a = target("a") })
	T.eq(#delta.added, 0, "nothing added")
	T.eq(#delta.removed, 0, "nothing removed")
	T.eq(#delta.changed, 0, "nothing changed")
end)

T.test("a dropped target is reported as removed", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a"), b = target("b") })
	local delta = OIH.registry:apply({ a = target("a") })
	T.eq(#delta.removed, 1, "one removed")
	T.eq(delta.removed[1].key, "b", "the right one")
	T.eq(OIH.registry:count(), 1, "one left tracked")
end)

T.test("a category change is reported as changed, carrying the previous record", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a", "secondary") })
	local delta = OIH.registry:apply({ a = target("a", "primary") })
	T.eq(#delta.changed, 1, "one changed")
	T.eq(delta.changed[1].category, "primary", "new category")
	T.eq(delta.changed[1].previous.category, "secondary", "previous record attached")
end)

T.test("the previous record is flattened so history cannot accumulate", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a", "primary") })
	for i = 1, 5 do
		OIH.registry:apply({ a = target("a", i % 2 == 0 and "primary" or "escape") })
	end
	local stored = OIH.registry:get("a")
	T.truthy(stored.previous, "one level of history is kept")
	T.eq(stored.previous.previous, nil, "and only one -- no chain back through the heist")
end)

T.test("a render-path change is reported as changed", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a", "primary", "contour") })
	local delta = OIH.registry:apply({ a = target("a", "primary", "waypoint") })
	T.eq(#delta.changed, 1, "switching from outline to marker is a change")
end)

T.test("a position change is reported as changed", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a", "primary", "waypoint", "1/1/1") })
	local delta = OIH.registry:apply({ a = target("a", "primary", "waypoint", "2/2/2") })
	T.eq(#delta.changed, 1, "a moved marker is a change")
end)

T.test("mixed deltas are reported together", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a", "primary"), b = target("b", "primary") })
	local delta = OIH.registry:apply({ a = target("a", "escape"), c = target("c") })
	T.eq(#delta.added, 1, "c added")
	T.eq(#delta.changed, 1, "a changed")
	T.eq(#delta.removed, 1, "b removed")
end)

T.test("apply with nothing desired removes everything", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a"), b = target("b") })
	local delta = OIH.registry:apply({})
	T.eq(#delta.removed, 2, "both removed")
	T.eq(OIH.registry:count(), 0, "nothing tracked")
end)

T.test("apply tolerates a malformed desired set", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a") })
	local delta = OIH.registry:apply(nil)
	T.eq(#delta.removed, 1, "nil treated as an empty set")
	T.eq(OIH.registry:count(), 0, "nothing tracked")
end)

T.test("clear reports everything as removed", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a"), b = target("b") })
	local delta = OIH.registry:clear()
	T.eq(#delta.removed, 2, "both reported so the presentation layer can undo them")
	T.eq(OIH.registry:count(), 0, "nothing tracked")
end)

T.test("the target cap truncates deterministically and says so", function()
	local OIH = fresh()
	local cap = OIH.const.TUNING.max_targets
	local desired = {}
	for i = 1, cap + 10 do
		local key = string.format("k%04d", i)
		desired[key] = target(key)
	end

	local delta = OIH.registry:apply(desired)
	T.eq(OIH.registry:count(), cap, "capped")
	T.eq(delta.overflow, 10, "overflow counted")
	T.truthy(OIH.registry:get("k0001"), "lowest key kept")
	T.eq(OIH.registry:get(string.format("k%04d", cap + 10)), nil, "highest key cut")

	local warned = false
	for _, line in ipairs(mock.log_lines()) do
		if line:find("target cap", 1, true) then warned = true end
	end
	T.truthy(warned, "truncation is never silent")
end)

T.test("keys are listed in a deterministic order", function()
	local OIH = fresh()
	OIH.registry:apply({ b = target("b"), a = target("a"), c = target("c") })
	local keys = OIH.registry:keys()
	T.eq(keys[1], "a", "sorted")
	T.eq(keys[3], "c", "sorted")
end)

T.test("reset drops everything without reporting deltas", function()
	local OIH = fresh()
	OIH.registry:apply({ a = target("a") })
	OIH.registry:reset()
	T.eq(OIH.registry:count(), 0, "empty")
	local delta = OIH.registry:apply({ a = target("a") })
	T.eq(#delta.added, 1, "re-added from scratch")
end)
