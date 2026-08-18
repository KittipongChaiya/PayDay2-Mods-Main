-- Objective Intelligence Highlight :: significance analysis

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
	mock.load("mission/reachability.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.reachability:clear_cache()
	mock.clear_log()
	return OIH
end

local function build(OIH, descriptors)
	OIH.graph:build(mock.mission_scripts({ main = descriptors }))
	OIH.reachability:clear_cache()
end

T.test("an interaction that leads to an objective is significant", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "obj_a", state = "complete" } },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.significant, "chain is significant")
	T.truthy(r.kinds.objective, "objective kind recorded")
	T.eq(r.objectives.obj_a, "complete", "objective id and state recorded")
end)

T.test("an interaction that leads nowhere meaningful is not significant", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementPlaySound", values = { on_executed = mock.edges(3) } },
		{ id = 3, class = "ElementDialogue", values = {} },
	})
	local r = OIH.reachability:analyse(1)
	T.falsy(r.significant, "flavour chain is not significant")
	T.eq(T.count(r.kinds), 0, "no kinds recorded")
end)

T.test("the element itself is never counted, only what it causes", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementObjective", values = { objective = "obj_a", on_executed = mock.edges() } },
	})
	T.falsy(OIH.reachability:analyse(1).significant, "an element does not make itself significant")
end)

T.test("significance travels through a chain of ordinary elements", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementPlaySound", values = { on_executed = mock.edges(3) } },
		{ id = 3, class = "ElementTimer", values = { on_executed = mock.edges(4) } },
		{ id = 4, class = "ElementMissionEnd", values = {} },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.kinds.mission_end, "reached the end of the heist through three hops")
end)

T.test("a toggle that enables an objective counts as a path", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { elements = { 3 }, on_executed = mock.edges() } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_b", state = "activate" } },
	})
	T.truthy(OIH.reachability:analyse(1).kinds.objective, "relay traversed")
end)

T.test("a toggle reaches the objective element it is there to enable", function()
	local OIH = fresh()
	-- The commonest shape in the vanilla scripts: interact -> toggle -> enables a
	-- currently DISABLED objective element. Gating the toggle's targets on their
	-- own enabled state would cut every one of these chains one hop short.
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { toggle = "on", elements = { 3 }, on_executed = mock.edges() } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_next", enabled = false } },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.significant, "the chain is followed through the toggle")
	T.eq(r.objectives.obj_next, "activate", "and the objective is recorded")
end)

T.test("a toggle pointing off is not counted as reaching its targets", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { toggle = "off", elements = { 3 }, on_executed = mock.edges() } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_x" } },
	})
	T.falsy(OIH.reachability:analyse(1).significant,
		"switching an objective element off is not a path to it")
end)

T.test("a disabled toggle still hides what is behind it", function()
	local OIH = fresh()
	-- The anti-spoiler gate moved to the toggle's OWN enabled state, which is the
	-- thing the mission actually controls.
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = {
			toggle = "on", elements = { 3 }, on_executed = mock.edges(), enabled = false,
		} },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_future", enabled = false } },
	})
	T.falsy(OIH.reachability:analyse(1).significant, "a gate the mission has not opened stays shut")
end)

T.test("an enabling edge is terminal, because enabling is not executing", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { toggle = "on", elements = { 3 }, on_executed = mock.edges() } },
		{ id = 3, class = "ElementPlaySound", values = { enabled = false, on_executed = mock.edges(4) } },
		{ id = 4, class = "ElementObjective", values = { objective = "obj_deep" } },
	})
	-- ElementToggle only sets `enabled`; something else still has to execute the
	-- element. Claiming everything downstream of a merely-enabled element is a
	-- consequence of this interaction would be an inference the script never makes.
	T.falsy(OIH.reachability:analyse(1).significant, "the walk stops at what the toggle enables")
end)

T.test("analyse_many merges several elements into one answer", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementUnitSequenceTrigger", values = { on_executed = mock.edges(3) } },
		{ id = 2, class = "ElementUnitSequenceTrigger", values = { on_executed = mock.edges(4) } },
		{ id = 3, class = "ElementEquipment", values = {} },
		{ id = 4, class = "ElementObjective", values = { objective = "obj_a", state = "complete" } },
	})
	local r = OIH.reachability:analyse_many({ 1, 2 })
	T.truthy(r.kinds.equipment, "first element's kind")
	T.truthy(r.kinds.objective, "second element's kind")
	T.eq(r.objectives.obj_a, "complete", "objectives merged")
	T.truthy(r.significant, "significant if any of them is")
end)

T.test("analyse_many on an empty or single list is the plain answer", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "obj_a" } },
	})
	T.falsy(OIH.reachability:analyse_many({}).significant, "empty list")
	T.falsy(OIH.reachability:analyse_many(nil).significant, "nil list")
	T.truthy(OIH.reachability:analyse_many({ 1 }).significant, "single id")
end)

T.test("traversal stops at a disabled element", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { elements = { 3 }, on_executed = mock.edges(), enabled = false } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_c" } },
	})
	T.falsy(OIH.reachability:analyse(1).significant, "a gate the mission has not opened hides what is behind it")
end)

T.test("a disabled significant element is not counted", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "obj_d", enabled = false } },
	})
	T.falsy(OIH.reachability:analyse(1).significant, "disabled objective element does not count")
end)

T.test("require_enabled=false sees through the gate", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { elements = { 3 }, on_executed = mock.edges(), enabled = false } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_c" } },
	})
	T.falsy(OIH.reachability:analyse(1, true).significant, "gated by default")
	T.truthy(OIH.reachability:analyse(1, false).significant, "spoiler mode sees the whole chain")
end)

T.test("several kinds on one chain are all recorded", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2, 3) } },
		{ id = 2, class = "ElementEquipment", values = { on_executed = mock.edges() } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_e", state = "activate" } },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.kinds.equipment, "equipment recorded")
	T.truthy(r.kinds.objective, "objective recorded")
end)

T.test("an objective element with objective 'none' records no objective id", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "none" } },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.kinds.objective, "kind still recorded")
	T.eq(T.count(r.objectives), 0, "no id recorded for the placeholder")
end)

T.test("a cycle terminates instead of hanging", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementPlaySound", values = { on_executed = mock.edges(3) } },
		{ id = 3, class = "ElementPlaySound", values = { on_executed = mock.edges(2, 4) } },
		{ id = 4, class = "ElementObjective", values = { objective = "obj_f" } },
	})
	local r = OIH.reachability:analyse(1)
	T.truthy(r.significant, "cycle walked without repeating")
	T.falsy(r.truncated, "a small cycle does not need truncation")
end)

T.test("a chain deeper than the bound is truncated, not fatal", function()
	local OIH = fresh()
	local descriptors = {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
	}
	local depth = OIH.const.TUNING.max_walk_depth + 5
	for i = 2, depth do
		descriptors[#descriptors + 1] =
			{ id = i, class = "ElementPlaySound", values = { on_executed = mock.edges(i + 1) } }
	end
	descriptors[#descriptors + 1] =
		{ id = depth + 1, class = "ElementObjective", values = { objective = "obj_far" } }
	build(OIH, descriptors)

	local r = OIH.reachability:analyse(1)
	T.truthy(r.truncated, "bound reported")
	T.falsy(r.significant, "the too-distant objective was not reached")
end)

T.test("a very wide graph is capped by the visit bound", function()
	local OIH = fresh()
	local edges = {}
	local descriptors = {}
	local width = OIH.const.TUNING.max_walk_visits + 50
	for i = 2, width do
		edges[#edges + 1] = i
		descriptors[#descriptors + 1] = { id = i, class = "ElementPlaySound", values = {} }
	end
	table.insert(descriptors, 1,
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(unpack(edges)) } })
	build(OIH, descriptors)

	local r = OIH.reachability:analyse(1)
	T.truthy(r.truncated, "visit bound reported")
	T.truthy(r.visits <= OIH.const.TUNING.max_walk_visits + 1, "visits stayed within the cap")
end)

T.test("dangling edges are skipped", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(999, 2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "obj_g" } },
	})
	T.truthy(OIH.reachability:analyse(1).significant, "missing element skipped, real one still found")
end)

T.test("analysing an unknown or nil id is empty and safe", function()
	local OIH = fresh()
	build(OIH, { { id = 1, class = "ElementInteraction", values = {} } })
	T.falsy(OIH.reachability:analyse(9999).significant, "unknown id")
	T.falsy(OIH.reachability:analyse(nil).significant, "nil id")
end)

T.test("analysis without a built graph is empty", function()
	local OIH = fresh()
	OIH.graph:clear()
	T.falsy(OIH.reachability:analyse(1).significant, "no graph, no answer")
end)

T.test("results are memoised until the generation changes", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementObjective", values = { objective = "obj_h" } },
	})
	OIH.reachability:analyse(1)
	local first = OIH.reachability:stats().walks
	OIH.reachability:analyse(1)
	T.eq(OIH.reachability:stats().walks, first, "second call served from cache")

	OIH.graph:bump_generation()
	OIH.reachability:analyse(1)
	T.eq(OIH.reachability:stats().walks, first + 1, "generation change forced a re-walk")
end)

T.test("a toggled gate changes the answer once the generation is bumped", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementToggle", values = { elements = { 3 }, on_executed = mock.edges(), enabled = false } },
		{ id = 3, class = "ElementObjective", values = { objective = "obj_i" } },
	})
	T.falsy(OIH.reachability:analyse(1).significant, "gated initially")

	OIH.graph:node(2).values.enabled = true
	OIH.graph:bump_generation()
	T.truthy(OIH.reachability:analyse(1).significant, "opening the gate exposes the objective")
end)

T.test("is_significant is a shorthand for the same answer", function()
	local OIH = fresh()
	build(OIH, {
		{ id = 1, class = "ElementInteraction", values = { on_executed = mock.edges(2) } },
		{ id = 2, class = "ElementLootSecuredTrigger", values = {} },
	})
	T.truthy(OIH.reachability:is_significant(1), "shorthand agrees")
	T.falsy(OIH.reachability:is_significant(2), "and for the negative case")
end)
