-- Objective Intelligence Highlight :: vanilla hook surface
--
-- The hooks are the mod's entire input; nothing else reads the game. These checks
-- cover both halves: that installation is feature-detected and idempotent, and
-- that each hook body does the small thing it is supposed to and nothing more.

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh(hook_opts)
	local hud = mock.hud_manager()
	mock.install_engine({ managers = { hud = hud } })
	mock.install_contour_ext()
	local recorder = mock.install_blt_hooks(hook_opts)
	local OIH = mock.load_all()
	OIH.log:set_level(OIH.log.TRACE)
	OIH.guard.reset_reports()
	OIH.controller:reset()
	OIH.hooks._installed = false
	OIH.hooks:subscribe(OIH.controller)
	mock.clear_log()
	return OIH, recorder
end

T.test("every expected hook is installed", function()
	local OIH, recorder = fresh()
	T.truthy(OIH.hooks:install(), "installation reported")

	for _, id in ipairs({
		"OIH_InteractAdd", "OIH_InteractRemove",
		"OIH_SetActive", "OIH_SetTweak",
		"OIH_Selected", "OIH_Unselect",
		"OIH_Obj_activate_objective", "OIH_Obj_complete_objective",
		"OIH_Obj_remove_objective",
		"OIH_ElementEnabled",
	}) do
		T.truthy(recorder.by_id[id], "missing hook: " .. id)
	end
end)

T.test("installation is idempotent", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	local after_first = recorder.count()
	T.falsy(OIH.hooks:install(), "second call declines")
	T.eq(recorder.count(), after_first, "nothing hooked twice")
end)

T.test("a class missing from the build is skipped, not fatal", function()
	local OIH, recorder = fresh({ classes = {
		ObjectInteractionManager = { "add_unit", "remove_unit" },
	} })
	T.truthy(OIH.hooks:install(), "installation still completes")
	T.eq(recorder.count(), 2, "only the available hooks installed")
	T.eq(recorder.by_id.OIH_SetActive, nil, "absent class skipped")
end)

T.test("a method missing from a present class is skipped", function()
	local OIH, recorder = fresh({ classes = {
		BaseInteractionExt = { "set_active" },
	} })
	OIH.hooks:install()
	T.truthy(recorder.by_id.OIH_SetActive, "present method hooked")
	T.eq(recorder.by_id.OIH_SetTweak, nil, "absent method skipped")
end)

T.test("a hook system that refuses is survived", function()
	local OIH = fresh({ fail = true })
	T.truthy(OIH.hooks:install(), "installation completes")
	T.truthy(true, "reaching here means the refusal was contained")
end)

T.test("element enable falls back to the core class when the lib one is absent", function()
	local OIH, recorder = fresh({ classes = {} })
	_G.CoreMissionScriptElement = { MissionScriptElement = { set_enabled = function() end } }
	OIH.hooks:install()
	T.truthy(recorder.by_id.OIH_ElementEnabled, "hooked through the core module")
	T.eq(recorder.by_id.OIH_ElementEnabled.method, "set_enabled", "correct method")
end)

T.test("element enable is hooked on only one class, never both", function()
	local OIH, recorder = fresh()
	_G.CoreMissionScriptElement = { MissionScriptElement = { set_enabled = function() end } }
	OIH.hooks:install()

	local n = 0
	for _, entry in ipairs(recorder.installed) do
		if entry.method == "set_enabled" then n = n + 1 end
	end
	T.eq(n, 1, "one hook, so the event is not raised twice per toggle")
end)

T.test("interactable add and remove reach the controller through the queue", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	local unit = mock.unit({ key = "u1" })

	recorder.fire("OIH_InteractAdd", nil, unit)
	T.eq(OIH.controller:unit_count(), 0, "the hook only queues; it does not act inside engine code")

	OIH.events:drain()
	T.eq(OIH.controller:unit_count(), 1, "delivered on drain")

	recorder.fire("OIH_InteractRemove", nil, unit)
	OIH.events:drain()
	T.eq(OIH.controller:unit_count(), 0, "removal delivered")
end)

T.test("interaction state changes mark the controller dirty", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	OIH.controller._dirty = false

	recorder.fire("OIH_SetActive")
	OIH.events:drain()
	T.truthy(OIH.controller._dirty, "activation change queued a re-evaluation")

	OIH.controller._dirty = false
	recorder.fire("OIH_SetTweak")
	OIH.events:drain()
	T.truthy(OIH.controller._dirty, "tweak change queued a re-evaluation")
end)

T.test("a mission element toggle defers the cache invalidation", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementInteraction", values = {} },
	} }))
	local generation = OIH.graph:generation()

	for _ = 1, 5 do recorder.fire("OIH_ElementEnabled") end
	OIH.events:drain()
	T.eq(OIH.graph:generation(), generation, "no invalidation inside the hook")

	OIH.controller:evaluate({ units = {}, has_equipment = function() return false end })
	T.eq(OIH.graph:generation(), generation + 1, "five toggles cost one invalidation")
end)

T.test("an element the index has never seen triggers a re-index", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	OIH.graph:build(mock.mission_scripts({ main = {
		{ id = 1, class = "ElementInteraction", values = {} },
	} }))
	OIH.controller._graph_pending = false

	-- Mission scripts create whole element sets at runtime for dynamically-placed
	-- instances (MissionScript:external_create_instance_elements). An id we do not
	-- have is the signal that our one-shot snapshot has gone stale.
	recorder.fire("OIH_ElementEnabled", { _id = 4242 })
	OIH.events:drain()
	T.truthy(OIH.controller._graph_pending, "re-index queued")

	OIH.controller._graph_pending = false
	recorder.fire("OIH_ElementEnabled", { _id = 1 })
	OIH.events:drain()
	T.falsy(OIH.controller._graph_pending, "a known element does not force a rebuild")
end)

T.test("objective transitions resynchronise from the manager's own tables", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	_G.managers.objectives = {
		get_active_objectives = function() return { obj_a = {} } end,
		get_completed_objectives = function() return { obj_old = {} } end,
	}

	recorder.fire("OIH_Obj_activate_objective")
	OIH.events:drain()
	T.truthy(OIH.mission_state:is_active("obj_a"), "active objective mirrored")
	T.truthy(OIH.mission_state:is_completed("obj_old"), "completed objective mirrored")
	T.truthy(OIH.controller._dirty, "re-evaluation queued")
end)

T.test("an objective transition with no manager present is survived", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	_G.managers.objectives = nil
	recorder.fire("OIH_Obj_complete_objective")
	OIH.events:drain()
	T.falsy(OIH.mission_state:has_active(), "nothing recorded, nothing raised")
end)

T.test("selection hooks act immediately on the aimed-at unit", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	OIH.contour.register_presets()

	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, OIH.const.CATEGORY.PRIMARY)
	local preset = OIH.const.CONTOUR_PRESET[OIH.const.CATEGORY.PRIMARY]

	-- Presentation only, so these are the one pair that does not go through the
	-- queue: they must land in the same frame as the player's aim.
	recorder.fire("OIH_Selected", { _unit = unit })
	T.eq(unit._contour:color_of(preset).x, 1, "white while aimed at")

	recorder.fire("OIH_Unselect", { _unit = unit })
	T.near(unit._contour:color_of(preset).x,
		select(1, OIH.palette.rgb(OIH.const.CATEGORY.PRIMARY)), 1e-6, "category colour restored")
end)

T.test("a selection hook on a unit we do not own is harmless", function()
	local OIH, recorder = fresh()
	OIH.hooks:install()
	recorder.fire("OIH_Selected", { _unit = mock.unit({ key = "other" }) })
	recorder.fire("OIH_Selected", { _unit = nil })
	T.truthy(true, "reaching here means nothing raised")
end)

T.test("hooks do nothing when the SuperBLT hook table is absent", function()
	local OIH = fresh()
	_G.Hooks = nil
	T.truthy(OIH.hooks:install(), "install completes")
	T.truthy(true, "no hook system, no hooks, no crash")
end)
