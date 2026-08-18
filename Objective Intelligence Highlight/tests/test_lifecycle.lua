-- Objective Intelligence Highlight :: end-to-end target lifecycle
--
-- Drives the controller with an injected world, so the whole decision pipeline --
-- element resolution, significance, classification, adapters, visibility,
-- diffing, presentation -- is exercised without the game.

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	local hud = mock.hud_manager()
	mock.install_engine({ managers = { hud = hud } })
	mock.install_contour_ext()
	local OIH = mock.load_all()
	OIH.log:set_level(OIH.log.WARN)
	OIH.guard.reset_reports()
	OIH.controller:reset()
	OIH.adapters.clear()
	OIH.contour.register_presets()
	mock.clear_log()
	return OIH, hud
end

-- A heist fragment: a hackable computer that completes the current objective, a
-- keycard pickup, and a gated future step behind a disabled toggle.
local function build_mission(OIH)
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 10, class = "ElementInteraction", values = {
			position = _G.Vector3(100, 0, 0),
			on_executed = mock.edges(11),
		} },
		{ id = 11, class = "ElementObjective", values = { objective = "obj_hack", state = "complete" } },

		{ id = 20, class = "ElementInteraction", values = {
			position = _G.Vector3(200, 0, 0),
			on_executed = mock.edges(21),
		} },
		{ id = 21, class = "ElementEquipment", values = { equipment = "keycard" } },

		{ id = 30, class = "ElementInteraction", values = {
			position = _G.Vector3(300, 0, 0),
			on_executed = mock.edges(31),
		} },
		{ id = 31, class = "ElementToggle", values = { elements = { 32 }, enabled = false } },
		{ id = 32, class = "ElementObjective", values = { objective = "obj_later", state = "activate" } },

		{ id = 40, class = "ElementInteraction", values = {
			position = _G.Vector3(400, 0, 0),
			on_executed = mock.edges(41),
		} },
		{ id = 41, class = "ElementPlaySound", values = {} },
	} }))
	OIH.reachability:clear_cache()
end

-- A live interactable at an element's position. `element` links it the way the
-- host does; omit it to exercise the client path (position matching).
local function interactable(key, position, opts)
	opts = opts or {}
	local unit = mock.unit({
		key = key,
		position = position,
		materials = opts.materials,
		tweak = opts.tweak or {},
		tweak_id = opts.tweak_id,
		active = opts.active,
	})
	if opts.element_id then
		unit._interaction._mission_element = { _id = opts.element_id }
	end
	return unit
end

local function world_of(...)
	local units = {}
	for _, unit in ipairs({ ... }) do
		units[#units + 1] = { key = unit:key(), unit = unit }
	end
	return {
		units = units,
		has_equipment = function() return false end,
		player_position = function() return _G.Vector3(0, 0, 0) end,
	}
end

local CAT

T.test("the objective target the heist selected is highlighted as primary", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:evaluate(world_of(computer))

	local target = OIH.registry:get("pc")
	T.truthy(target, "tracked")
	T.eq(target.category, CAT.PRIMARY, "the current objective's target")
	T.truthy(computer._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]), "outlined in the primary colour")
end)

T.test("an identical but inactive candidate is not highlighted", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	-- Two computers; the mission script activated only one. This is the whole
	-- "only the correct one" behaviour, and it comes from vanilla state.
	local right = interactable("right", _G.Vector3(100, 0, 0), { element_id = 10 })
	local wrong = interactable("wrong", _G.Vector3(100, 0, 0), { element_id = 10, active = false })

	OIH.controller:evaluate(world_of(right, wrong))
	T.truthy(OIH.registry:get("right"), "the selected candidate is tracked")
	T.eq(OIH.registry:get("wrong"), nil, "the deactivated candidate is left alone")
end)

T.test("a disabled interaction is treated as not exposed", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local unit = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	unit._interaction._disabled = true
	OIH.controller:evaluate(world_of(unit))
	T.eq(OIH.registry:count(), 0, "an active-but-disabled interaction is not a target")
end)

T.test("an equipment pickup is highlighted as a collectible", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	local keycard = interactable("card", _G.Vector3(200, 0, 0), { element_id = 20 })
	OIH.controller:evaluate(world_of(keycard))
	T.eq(OIH.registry:get("card").category, CAT.COLLECTIBLE, "its own colour, not an objective colour")
end)

T.test("carryable loot is highlighted as a collectible", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	-- Shadow Raid's loot: money, weapons, coke, armour. The tweak (money_wrap)
	-- declares no equipment field, and no mission element sits at the bag's
	-- position -- CarryData is the only evidence there is.
	for _, carry in ipairs({ "money", "weapon", "coke", "artifact", "server" }) do
		local bag = mock.unit({
			key = carry,
			position = _G.Vector3(600, 0, 0),
			tweak_id = "money_wrap",
			tweak = { text_id = "debug_interact_money_wrap_take_money", blocked_hint = "carry_block" },
			carry_id = carry,
		})
		OIH.controller:evaluate(world_of(bag))
		T.eq(OIH.registry:get(carry).category, CAT.COLLECTIBLE, carry .. " is a collectible")
	end
end)

local function loot_bag(key, carry_id, opts)
	opts = opts or {}
	return mock.unit({
		key = key,
		position = _G.Vector3(600, 0, 0),
		tweak_id = "money_wrap",
		tweak = { text_id = "debug_interact_money_wrap_take_money", blocked_hint = "carry_block" },
		carry_id = carry_id,
		dropped_by = opts.dropped_by,
	})
end

T.test("body bags and hostages are not highlighted by default", function()
	local OIH = fresh()
	build_mission(OIH)
	-- Bodies are carryables like any bag -- tweak_data.carry.person.type is
	-- "being" -- so without the filter they would light up alongside the loot.
	OIH.controller:evaluate(world_of(loot_bag("body", "person"), loot_bag("vip", "special_person")))
	T.eq(OIH.registry:count(), 0, "bodies stay dark")
end)

T.test("body bags can be switched back on", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.config:set("highlight_body_bags", true)
	OIH.controller:evaluate(world_of(loot_bag("body", "person")))
	T.eq(OIH.registry:get("body").category, CAT.COLLECTIBLE, "shown on request")
end)

T.test("a bag a player dropped is not highlighted by default", function()
	local OIH = fresh()
	build_mission(OIH)
	-- latest_peer_id is set only by PlayerManager:sync_carry_data, which runs only
	-- when a bag is thrown down.
	OIH.controller:evaluate(world_of(loot_bag("thrown", "money", { dropped_by = 3 })))
	T.eq(OIH.registry:count(), 0, "already found and moved, so nothing new to say")
end)

T.test("a dropped bag from the host peer id is still treated as dropped", function()
	local OIH = fresh()
	build_mission(OIH)
	-- `peer and peer:id() or 0` means the recorded id can legitimately be 0; it is
	-- the presence of the field that marks the drop, not its value.
	OIH.controller:evaluate(world_of(loot_bag("thrown", "money", { dropped_by = 0 })))
	T.eq(OIH.registry:count(), 0, "peer id 0 still means a drop happened")
end)

T.test("dropped bags can be switched back on to find one left behind", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.config:set("highlight_dropped_bags", true)
	OIH.controller:evaluate(world_of(loot_bag("thrown", "money", { dropped_by = 3 })))
	T.eq(OIH.registry:get("thrown").category, CAT.COLLECTIBLE, "shown on request")
end)

T.test("world loot is unaffected by either filter", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.controller:evaluate(world_of(loot_bag("money", "money")))
	T.eq(OIH.registry:get("money").category, CAT.COLLECTIBLE, "untouched loot still highlighted")
end)

T.test("a non-carryable prop is not turned into loot by the carry check", function()
	local OIH = fresh()
	build_mission(OIH)
	local prop = mock.unit({ key = "prop", position = _G.Vector3(650, 0, 0), tweak = {} })
	OIH.controller:evaluate(world_of(prop))
	T.eq(OIH.registry:count(), 0, "no carry data, no pickup, no guess")
end)

T.test("a keycard is highlighted as a collectible", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	-- The real shape of tweak_data.interaction.pickup_keycard: no
	-- special_equipment_block, no special_equipment, and no mission element at its
	-- position. Everything the mod knows comes from the extension's own
	-- _special_equipment field.
	local keycard = mock.unit({
		key = "keycard",
		position = _G.Vector3(777, 0, 0),
		tweak_id = "pickup_keycard",
		tweak = { text_id = "hud_int_pickup_keycard", blocked_hint = "full_keycard" },
		gives_equipment = "keycard",
	})
	OIH.controller:evaluate(world_of(keycard))
	T.eq(OIH.registry:get("keycard").category, CAT.COLLECTIBLE, "keycards are collectibles")
end)

T.test("a pickup is recognised from its tweak data alone", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	-- No mission element resolves for this one; the interaction tweak is the only
	-- evidence, which is the situation on a prop with its own interaction.
	local planks = interactable("planks", _G.Vector3(999, 0, 0), {
		tweak = { special_equipment_block = "boards" },
		tweak_id = "pickup_boards",
	})
	OIH.controller:evaluate(world_of(planks))
	T.eq(OIH.registry:get("planks").category, CAT.COLLECTIBLE, "collectible without any script linkage")
end)

T.test("a future objective behind a disabled gate stays dark", function()
	local OIH = fresh()
	build_mission(OIH)

	local future = interactable("future", _G.Vector3(300, 0, 0), { element_id = 30 })
	OIH.controller:evaluate(world_of(future))
	T.eq(OIH.registry:count(), 0, "the heist has not exposed this step yet")
end)

T.test("opening the gate exposes the step on the next evaluation", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	local future = interactable("future", _G.Vector3(300, 0, 0), { element_id = 30 })
	OIH.controller:evaluate(world_of(future))
	T.eq(OIH.registry:count(), 0, "hidden while gated")

	OIH.graph:node(31).values.enabled = true
	OIH.controller:note_element_state_changed()
	OIH.controller:evaluate(world_of(future))

	T.eq(OIH.registry:get("future").category, CAT.SECONDARY, "now visible, as a not-yet-current step")
end)

T.test("a flavour interaction is never highlighted", function()
	local OIH = fresh()
	build_mission(OIH)

	local noise = interactable("noise", _G.Vector3(400, 0, 0), { element_id = 40 })
	OIH.controller:evaluate(world_of(noise))
	T.eq(OIH.registry:count(), 0, "no significant chain, no highlight")
end)

T.test("an objective becoming current re-colours its target in place", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:evaluate(world_of(computer))
	T.eq(OIH.registry:get("pc").category, CAT.SECONDARY, "not the current task yet")

	OIH.mission_state:snapshot({ obj_hack = {} }, {})
	OIH.controller:evaluate(world_of(computer))

	T.eq(OIH.registry:get("pc").category, CAT.PRIMARY, "promoted")
	T.eq(computer._contour:preset_count(), 1, "recoloured in place, not double-outlined")
end)

T.test("a target with no renderable geometry gets a marker instead", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	-- A mission interaction dummy: real interaction, no material to outline.
	local dummy = interactable("dummy", _G.Vector3(100, 0, 0), { element_id = 10, materials = 0 })
	OIH.controller:evaluate(world_of(dummy))

	T.eq(OIH.registry:get("dummy").render, OIH.presenter.WAYPOINT, "marker path chosen")
	T.eq(hud:count(), 1, "marker on the HUD")

	local data = hud._waypoints[OIH.waypoint.id_for("dummy")].init_data
	local r = select(1, OIH.palette.rgb(CAT.PRIMARY))
	T.near(data.color.r, r, 1e-6, "marker carries the same category colour an outline would have")
	T.eq(data.position.x, 100, "at the interaction's own position")
end)

T.test("a client resolves the element by position when the host link is absent", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	-- ElementInteraction only sets _mission_element on the host, so a client sees
	-- the same dummy with no link at all.
	local dummy = interactable("dummy", _G.Vector3(100, 0, 0))
	OIH.controller:evaluate(world_of(dummy))
	T.eq(OIH.registry:get("dummy").category, CAT.PRIMARY, "same answer as the host reaches")
end)

T.test("a world-placed prop resolves through its sequence trigger", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	-- A safe, fuse box or valve carries its own interaction extension: no mission
	-- element is attached to it and no ElementInteraction sits at its position, so
	-- the sequence trigger is the only generic link to the script. Without this
	-- path the whole class of objective props is invisible.
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 50, class = "ElementUnitSequenceTrigger", values = {
			sequence_list = { { unit_id = 8100, sequence = "interact" } },
			on_executed = mock.edges(51),
		} },
		{ id = 51, class = "ElementObjective", values = { objective = "obj_open", state = "complete" } },
	} }))
	OIH.reachability:clear_cache()
	OIH.mission_state:snapshot({ obj_open = {} }, {})

	local safe = mock.unit({ key = "safe", position = _G.Vector3(9, 9, 9), unit_id = 8100 })
	OIH.controller:evaluate(world_of(safe))

	T.eq(OIH.registry:get("safe").category, CAT.PRIMARY, "the correct safe is the current objective")
end)

T.test("a prop watched by several triggers merges what they lead to", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 60, class = "ElementUnitSequenceTrigger", values = {
			sequence_list = { { unit_id = 8200, sequence = "a" } }, on_executed = mock.edges(62),
		} },
		{ id = 61, class = "ElementUnitSequenceTrigger", values = {
			sequence_list = { { unit_id = 8200, sequence = "b" } }, on_executed = mock.edges(63),
		} },
		{ id = 62, class = "ElementPlaySound", values = {} },
		{ id = 63, class = "ElementMissionEnd", values = {} },
	} }))
	OIH.reachability:clear_cache()

	local door = mock.unit({ key = "door", position = _G.Vector3(1, 2, 3), unit_id = 8200 })
	OIH.controller:evaluate(world_of(door))
	T.eq(OIH.registry:get("door").category, CAT.ESCAPE, "the significant trigger is not lost to the other")
end)

T.test("a prop no trigger watches is still left alone", function()
	local OIH = fresh()
	build_mission(OIH)
	local scenery = mock.unit({ key = "scenery", position = _G.Vector3(50, 50, 50), unit_id = 9999 })
	OIH.controller:evaluate(world_of(scenery))
	T.eq(OIH.registry:count(), 0, "no link, no guess")
end)

T.test("an interactable that comes back is live again, not finished", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:note_unit_added(computer)
	OIH.controller:evaluate(world_of(computer))

	-- A mission phase deactivates it, then a later phase brings it back. Before
	-- the fix the first deactivation flagged it COMPLETED for the whole heist.
	OIH.controller:note_unit_removed(computer)
	OIH.controller:note_unit_added(computer)
	OIH.controller:evaluate(world_of(computer))

	T.eq(OIH.registry:get("pc").category, CAT.PRIMARY, "highlighted again, in its real category")
end)

T.test("a used target becomes completed and is hidden by default", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:note_unit_added(computer)
	OIH.controller:evaluate(world_of(computer))
	T.truthy(OIH.registry:get("pc"), "tracked while live")

	-- Using it deactivates the interaction, which removes it from the manager.
	OIH.controller:note_unit_removed(computer)
	computer._interaction._active = false
	OIH.controller:evaluate(world_of(computer))

	T.eq(OIH.registry:count(), 0, "finished work stops competing for attention")
	T.eq(computer._contour:preset_count(), 0, "outline released")

	OIH.config:set("show_completed", true)
	OIH.controller:evaluate(world_of(computer))
	T.eq(OIH.registry:get("pc").category, CAT.COMPLETED, "shown in the finished colour on request")
end)

T.test("the master switch clears everything that was applied", function()
	local OIH, hud = fresh()
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	local dummy = interactable("dummy", _G.Vector3(200, 0, 0), { element_id = 20, materials = 0 })
	OIH.controller:evaluate(world_of(computer, dummy))
	T.truthy(OIH.registry:count() > 0, "tracking something")

	OIH.config:set("enabled", false)
	OIH.controller:evaluate(world_of(computer, dummy))

	T.eq(OIH.registry:count(), 0, "nothing tracked")
	T.eq(computer._contour:preset_count(), 0, "outline removed")
	T.eq(hud:count(), 0, "marker removed")
	T.falsy(computer._interaction._override, "the interaction's contour override handed back")
end)

T.test("the spoiler switch reveals gated steps", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	build_mission(OIH)

	local future = interactable("future", _G.Vector3(300, 0, 0), { element_id = 30 })
	OIH.config:set("reveal_unexposed", true)
	OIH.controller:evaluate(world_of(future))

	T.truthy(OIH.registry:get("future"), "revealed on request")
	T.eq(OIH.registry:get("future").category, CAT.SECONDARY, "classified through the gate")
end)

T.test("an adapter can drop a candidate the generic pass produced", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})
	OIH.adapters.register("test", { resolve = function() return { pc = { drop = true } } end })

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:evaluate(world_of(computer))
	T.eq(OIH.registry:count(), 0, "adapter narrowed the set")
end)

T.test("an adapter cannot reveal a target the mission has not exposed", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.adapters.register("spoiler", { resolve = function()
		return { future = { category = "primary" } }
	end })

	local future = interactable("future", _G.Vector3(300, 0, 0), { element_id = 30 })
	OIH.controller:evaluate(world_of(future))
	T.eq(OIH.registry:count(), 0, "the visibility policy runs after adapters and still hides it")
end)

T.test("a destroyed unit is dropped from the watch set", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:note_unit_added(computer)
	T.eq(OIH.controller:unit_count(), 1, "watched")

	computer._alive = false
	OIH.controller:world()
	T.eq(OIH.controller:unit_count(), 0, "dead unit forgotten")
end)

T.test("membership tracking ignores duplicates and unknown units", function()
	local OIH = fresh()
	local unit = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	T.truthy(OIH.controller:note_unit_added(unit), "added")
	T.falsy(OIH.controller:note_unit_added(unit), "adding twice is a no-op")
	T.falsy(OIH.controller:note_unit_added(nil), "nil ignored")
	T.falsy(OIH.controller:note_unit_removed(interactable("other", _G.Vector3(0, 0, 0))), "unknown unit ignored")
end)

T.test("evaluation runs only when something marked the state dirty", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.controller._active = true
	OIH.controller._dirty = false
	OIH.controller._graph_pending = false

	local before = OIH.controller:stats().evaluations
	OIH.controller:update()
	OIH.controller:update()
	T.eq(OIH.controller:stats().evaluations, before, "an idle frame does no work")

	OIH.controller:mark_dirty("test")
	OIH.controller:update()
	T.eq(OIH.controller:stats().evaluations, before + 1, "one evaluation after a change")

	OIH.controller:update()
	T.eq(OIH.controller:stats().evaluations, before + 1, "and only one")
end)

T.test("reset releases everything and forgets the heist", function()
	local OIH, hud = fresh()
	build_mission(OIH)
	OIH.mission_state:snapshot({ obj_hack = {} }, {})

	local computer = interactable("pc", _G.Vector3(100, 0, 0), { element_id = 10 })
	OIH.controller:note_unit_added(computer)
	OIH.controller:evaluate(world_of(computer))

	OIH.controller:reset()
	T.eq(OIH.registry:count(), 0, "no targets")
	T.eq(OIH.controller:unit_count(), 0, "no watched units")
	T.eq(computer._contour:preset_count(), 0, "outline released")
	T.eq(hud:count(), 0, "HUD clean")
	T.falsy(OIH.graph:is_built(), "mission graph dropped")
	T.falsy(OIH.mission_state:has_active(), "objective mirror cleared")
end)

T.test("a report can be produced without the game running", function()
	local OIH = fresh()
	build_mission(OIH)
	OIH.log:set_level(OIH.log.INFO)
	mock.clear_log()

	local stats = OIH.selftest.report()
	T.truthy(stats, "stats returned")
	local found = false
	for _, line in ipairs(mock.log_lines()) do
		if line:find("diagnostic report", 1, true) then found = true end
	end
	T.truthy(found, "report written to the log")
end)
