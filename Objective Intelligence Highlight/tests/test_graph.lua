-- Objective Intelligence Highlight :: mission-script index

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("mission/graph.lua")
	OIH.log:set_level(OIH.log.TRACE)
	mock.clear_log()
	return OIH
end

-- interact(100) -> toggle(101) -> objective(102)
local function sample_scripts()
	return mock.mission_scripts({
		main = {
			{ id = 100, class = "ElementInteraction", values = {
				position = _G.Vector3(1000, 2000, 300),
				tweak_data_id = "gen_hack_pc",
				on_executed = mock.edges(101),
			} },
			{ id = 101, class = "ElementToggle", values = {
				elements = { 102 },
				on_executed = mock.edges(),
			} },
			{ id = 102, class = "ElementObjective", values = {
				objective = "obj_hack",
				state = "activate",
				enabled = false,
			} },
			{ id = 103, class = "ElementEnableUnit", values = {
				unit_ids = { 5001, 5002 },
			} },
			{ id = 104, class = "ElementDisableUnit", values = {
				unit_id = 5001,
			} },
		},
	})
end

T.test("build indexes every element with its class", function()
	local OIH = fresh()
	T.truthy(OIH.graph:build(sample_scripts()), "build reported success")
	T.truthy(OIH.graph:is_built(), "graph is built")
	T.eq(OIH.graph:class_of(100), "ElementInteraction", "class recovered from element groups")
	T.eq(OIH.graph:class_of(102), "ElementObjective", "objective class recovered")
	T.eq(OIH.graph:stats().elements, 5, "all elements indexed")
end)

T.test("build on an empty or malformed input is a contained failure", function()
	local OIH = fresh()
	T.falsy(OIH.graph:build(nil), "nil input reported as not built")
	T.falsy(OIH.graph:is_built(), "graph not built")
	T.falsy(OIH.graph:build({}), "empty script map reported as not built")
	T.falsy(OIH.graph:build({ broken = { no_elements = true } }), "script without _elements skipped")
end)

T.test("unknown values tables are skipped rather than indexed", function()
	local OIH = fresh()
	local scripts = mock.mission_scripts({ main = {
		{ id = 1, class = "ElementInteraction", values = {} },
	} })
	scripts.main._elements[2] = { _id = 2 } -- element with no _values
	OIH.graph:build(scripts)
	T.eq(OIH.graph:node(2), nil, "valueless element not indexed")
	T.truthy(OIH.graph:node(1), "well-formed element indexed")
end)

T.test("successors follow on_executed", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.same_set(OIH.graph:successors(100), { 101 }, "interaction executes the toggle")
end)

T.test("a toggle's targets are an enabling edge, not an executing one", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	-- The two edge kinds are distinct because they are gated differently: a toggle
	-- exists to enable elements that are currently disabled.
	T.eq(#OIH.graph:successors(101), 0, "a toggle does not execute its targets")
	T.same_set(OIH.graph:enables(101), { 102 }, "it enables them")
end)

T.test("a toggle pointing off is not followed", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementToggle", values = { toggle = "off", elements = { 2 } } },
		{ id = 2, class = "ElementObjective", values = {} },
	} }))
	T.eq(#OIH.graph:enables(1), 0, "disabling an objective element is not a path to it")
end)

T.test("a toggle that flips is followed, because a flip enables a disabled element", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementToggle", values = { elements = { 2 } } },
		{ id = 2, class = "ElementObjective", values = { enabled = false } },
	} }))
	T.same_set(OIH.graph:enables(1), { 2 }, "no explicit direction means flip")
end)

T.test("only toggles have enabling edges", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.eq(#OIH.graph:enables(100), 0, "an interaction enables nothing")
	T.eq(#OIH.graph:enables(9999), 0, "unknown id is empty")
end)

T.test("a counter relay executes its elements and is gated normally", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementCounterOperator", values = { elements = { 2 }, on_executed = mock.edges() } },
		{ id = 2, class = "ElementCounter", values = {} },
	} }))
	-- A counter operator ticks a counter; it does not enable anything, so this
	-- stays an ordinary executing edge.
	T.same_set(OIH.graph:successors(1), { 2 }, "counter reached by execution")
	T.eq(#OIH.graph:enables(1), 0, "and not by enabling")
end)

T.test("a non-relay element's elements list is not traversed", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementSetOutline", values = { elements = { 2 }, on_executed = mock.edges() } },
		{ id = 2, class = "ElementObjective", values = {} },
	} }))
	T.eq(#OIH.graph:successors(1), 0, "only relay classes expose their elements list")
end)

T.test("edges deduplicate and tolerate malformed entries", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementToggle", values = {
			on_executed = { { id = 2 }, { id = 2 }, "not a table", {} },
			elements = { 3, 3 },
		} },
		{ id = 2, class = "ElementObjective", values = {} },
		{ id = 3, class = "ElementObjective", values = {} },
	} }))
	T.same_set(OIH.graph:successors(1), { 2 }, "duplicates collapsed, junk ignored")
	T.same_set(OIH.graph:enables(1), { 3 }, "enabling edges deduplicate too")
end)

T.test("successors of an unknown id is empty", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.eq(#OIH.graph:successors(9999), 0, "unknown id yields no successors")
end)

T.test("enabled reflects the element's values and defaults to false when unknown", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.truthy(OIH.graph:enabled(100), "interaction enabled")
	T.falsy(OIH.graph:enabled(102), "objective element disabled")
	T.falsy(OIH.graph:enabled(9999), "unknown id is not enabled")
end)

T.test("elements_of_class returns every member", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.eq(#OIH.graph:elements_of_class("ElementObjective"), 1, "one objective element")
	T.eq(#OIH.graph:interaction_nodes(), 1, "one interaction element")
	T.eq(#OIH.graph:elements_of_class("NoSuchClass"), 0, "unknown class is empty")
end)

T.test("an interaction element is found by its exact spawn position", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	local node = OIH.graph:node_at_position(_G.Vector3(1000, 2000, 300))
	T.truthy(node, "element found")
	T.eq(node.id, 100, "correct element")
end)

T.test("position lookup absorbs float noise but is not a proximity search", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.truthy(OIH.graph:node_at_position(_G.Vector3(1000.4, 2000, 300)), "sub-grid noise still matches")
	T.eq(OIH.graph:node_at_position(_G.Vector3(1400, 2000, 300)), nil, "a nearby prop does not match")
end)

T.test("an ambiguous position resolves to nil rather than guessing", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementInteraction", values = { position = _G.Vector3(0, 0, 0) } },
		{ id = 2, class = "ElementInteraction", values = { position = _G.Vector3(0, 0, 0) } },
	} }))
	T.eq(OIH.graph:node_at_position(_G.Vector3(0, 0, 0)), nil, "two elements at one point is unresolved")
end)

T.test("position lookup tolerates a missing or malformed position", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	T.eq(OIH.graph:node_at_position(nil), nil, "nil position")
	T.eq(OIH.graph:node_at_position("nonsense"), nil, "wrong type")
	T.eq(OIH.graph:node_at_position({ x = 1 }), nil, "incomplete vector")
end)

T.test("only interaction elements enter the position index", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementWaypoint", values = { position = _G.Vector3(7, 7, 7) } },
	} }))
	T.eq(OIH.graph:node_at_position(_G.Vector3(7, 7, 7)), nil, "non-interaction elements are not indexed by position")
end)

T.test("sequence triggers are indexed by the world unit they watch", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementUnitSequenceTrigger", values = {
			sequence_list = { { unit_id = 5001, sequence = "interact" } },
		} },
		{ id = 2, class = "ElementUnitSequenceTrigger", values = {
			sequence_list = { { unit_id = 5001, sequence = "done" }, { unit_id = 5002, sequence = "x" } },
		} },
	} }))
	T.eq(#OIH.graph:sequence_triggers_for_unit(5001), 2, "a unit watched by two triggers finds both")
	T.eq(#OIH.graph:sequence_triggers_for_unit(5002), 1, "every entry in the list is indexed")
	T.eq(#OIH.graph:sequence_triggers_for_unit(nil), 0, "nil unit id is empty")
	T.eq(#OIH.graph:sequence_triggers_for_unit(1234), 0, "unwatched unit is empty")
end)

T.test("the legacy single-unit sequence trigger shape is indexed too", function()
	local OIH = fresh()
	-- ElementUnitSequenceTrigger:init normalises unit_id + sequence into
	-- sequence_list, but only when sequence_list was absent -- so both shapes can
	-- be present in the parsed values.
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementUnitSequenceTrigger", values = { unit_id = 7001, sequence = "open" } },
	} }))
	T.eq(#OIH.graph:sequence_triggers_for_unit(7001), 1, "found")
end)

T.test("only sequence triggers enter the unit index", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	-- ElementEnableUnit names units too, but "the mission can enable this prop"
	-- says nothing about what interacting with it achieves.
	T.eq(#OIH.graph:sequence_triggers_for_unit(5001), 0, "enable/disable elements are not a resolution path")
	T.eq(#OIH.graph:sequence_triggers_for_unit(5002), 0, "nor are their unit_ids arrays")
end)

T.test("rebuilding replaces the index and bumps the generation", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	local first = OIH.graph:generation()
	OIH.graph:build(mock.mission_scripts({ other = {
		{ id = 700, class = "ElementInteraction", values = { position = _G.Vector3(0, 0, 0) } },
	} }))
	T.truthy(OIH.graph:generation() > first, "generation advanced")
	T.eq(OIH.graph:node(100), nil, "previous elements gone")
	T.truthy(OIH.graph:node(700), "new elements present")
end)

T.test("bump_generation invalidates memoised answers without a rebuild", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	local before = OIH.graph:generation()
	T.eq(OIH.graph:bump_generation(), before + 1, "generation advanced by one")
end)

T.test("clear empties the index", function()
	local OIH = fresh()
	OIH.graph:build(sample_scripts())
	OIH.graph:clear()
	T.falsy(OIH.graph:is_built(), "not built after clear")
	T.eq(OIH.graph:stats().elements, 0, "no elements")
	T.eq(OIH.graph:node(100), nil, "lookups return nil")
end)

T.test("elements from several scripts share one index", function()
	local OIH = fresh()
	OIH.graph:build(mock.mission_scripts({
		a = { { id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } } },
		b = { { id = 2, class = "ElementObjective", values = {} } },
	}))
	T.truthy(OIH.graph:node(1), "element from the first script")
	T.truthy(OIH.graph:node(2), "element from the second script")
	T.same_set(OIH.graph:successors(1), { 2 }, "cross-script edge resolves")
end)
