-- Objective Intelligence Highlight :: objective state mirror

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("mission/state.lua")
	OIH.mission_state:reset()
	return OIH
end

T.test("a fresh mirror has nothing active or completed", function()
	local OIH = fresh()
	local S = OIH.mission_state
	T.falsy(S:has_active(), "nothing active")
	T.eq(#S:active_ids(), 0, "no active ids")
	T.eq(#S:completed_ids(), 0, "no completed ids")
	T.falsy(S:is_active("anything"), "unknown id is not active")
	T.falsy(S:is_active(nil), "nil id is not active")
end)

T.test("snapshot replaces the mirror wholesale", function()
	local OIH = fresh()
	local S = OIH.mission_state
	T.truthy(S:snapshot({ obj_a = {}, obj_b = {} }, { obj_old = {} }), "change reported")
	T.truthy(S:is_active("obj_a"), "obj_a active")
	T.truthy(S:is_completed("obj_old"), "obj_old completed")

	S:snapshot({ obj_c = {} }, {})
	T.falsy(S:is_active("obj_a"), "previous active entry dropped")
	T.truthy(S:is_active("obj_c"), "new entry present")
	T.falsy(S:is_completed("obj_old"), "previous completed entry dropped")
end)

T.test("an identical snapshot reports no change", function()
	local OIH = fresh()
	local S = OIH.mission_state
	S:snapshot({ obj_a = {} }, {})
	local revision = S:revision()
	T.falsy(S:snapshot({ obj_a = {} }, {}), "no-op reported")
	T.eq(S:revision(), revision, "revision unchanged")
end)

T.test("snapshot tolerates missing or malformed maps", function()
	local OIH = fresh()
	local S = OIH.mission_state
	S:snapshot(nil, nil)
	T.falsy(S:has_active(), "nil maps are empty maps")
	S:snapshot("nonsense", 42)
	T.falsy(S:has_active(), "wrong types are empty maps")
end)

T.test("a partially completed counted objective stays active", function()
	local OIH = fresh()
	local S = OIH.mission_state
	-- ObjectivesManager:complete_objective returns early for an objective with an
	-- `amount` until the count is reached, leaving it in the active set. Reading
	-- the manager's own tables after the fact gets this right for free.
	S:snapshot({ obj_bags = {} }, {})
	S:snapshot({ obj_bags = {} }, {})
	T.truthy(S:is_active("obj_bags"), "still the current task")
	T.falsy(S:is_completed("obj_bags"), "not completed yet")

	S:snapshot({}, { obj_bags = {} })
	T.falsy(S:is_active("obj_bags"), "finished")
	T.truthy(S:is_completed("obj_bags"), "recorded as completed")
end)

T.test("complete_and_activate is reflected in a single snapshot", function()
	local OIH = fresh()
	local S = OIH.mission_state
	S:snapshot({ obj_first = {} }, {})
	S:snapshot({ obj_second = {} }, { obj_first = {} })
	T.falsy(S:is_active("obj_first"), "previous task closed")
	T.truthy(S:is_completed("obj_first"), "and recorded completed")
	T.truthy(S:is_active("obj_second"), "new task current")
end)

T.test("the revision advances on every real change and only then", function()
	local OIH = fresh()
	local S = OIH.mission_state
	local start = S:revision()
	S:snapshot({ obj_a = {} }, {})
	T.eq(S:revision(), start + 1, "change advanced the revision")
	S:snapshot({ obj_a = {} }, {})
	T.eq(S:revision(), start + 1, "no-op did not")
	S:snapshot({}, { obj_a = {} })
	T.eq(S:revision(), start + 2, "completion advanced it")
end)

T.test("reset clears the mirror and advances the revision", function()
	local OIH = fresh()
	local S = OIH.mission_state
	S:snapshot({ obj_a = {} }, {})
	local revision = S:revision()
	S:reset()
	T.falsy(S:has_active(), "cleared")
	T.truthy(S:revision() > revision, "revision advanced so cached decisions are dropped")
end)

T.test("id lists are sorted for deterministic output", function()
	local OIH = fresh()
	local S = OIH.mission_state
	S:snapshot({ obj_c = {}, obj_a = {}, obj_b = {} }, {})
	local ids = S:active_ids()
	T.eq(ids[1], "obj_a", "sorted first")
	T.eq(ids[2], "obj_b", "sorted second")
	T.eq(ids[3], "obj_c", "sorted third")
end)
