-- Objective Intelligence Highlight :: outline presentation

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	mock.install_contour_ext()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("present/palette.lua")
	mock.load("present/contour.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.guard.reset_reports()
	mock.clear_log()
	return OIH
end

local CAT

T.test("presets are registered into _types", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	T.truthy(OIH.contour.register_presets(), "registration succeeded")
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local name = OIH.const.CONTOUR_PRESET[category]
		T.truthy(_G.ContourExt._types[name], name .. " registered")
	end
end)

T.test("registration never touches indexed_types, the contour sync wire format", function()
	local OIH = fresh()
	local before = #_G.ContourExt.indexed_types
	local snapshot = { unpack(_G.ContourExt.indexed_types) }
	OIH.contour.register_presets()
	T.eq(#_G.ContourExt.indexed_types, before, "array length unchanged")
	for i, name in ipairs(snapshot) do
		T.eq(_G.ContourExt.indexed_types[i], name, "index " .. i .. " unchanged")
	end
end)

T.test("registered presets are inert so they cost nothing per frame", function()
	local OIH = fresh()
	OIH.contour.register_presets()
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local preset = _G.ContourExt._types[OIH.const.CONTOUR_PRESET[category]]
		T.falsy(preset.fadeout, "no fadeout, so no contour update tick")
		T.falsy(preset.ray_check, "no raycast, so no per-frame line of sight test")
		T.falsy(preset.material_swap_required, "no material swap, so no base extension needed")
		T.falsy(preset.trigger_marked_event, "no mission marked/unmarked event, so achievements are untouched")
		T.falsy(preset.damage_bonus, "no damage bonus, so gameplay is untouched")
		T.eq(preset.priority, OIH.const.CONTOUR_PRIORITY, "declared priority")
	end
end)

T.test("registration is idempotent and safe without ContourExt", function()
	local OIH = fresh()
	T.truthy(OIH.contour.register_presets(), "first call")
	T.truthy(OIH.contour.register_presets(), "second call is a no-op")

	OIH.contour._registered = false
	mock.remove_contour_ext()
	T.falsy(OIH.contour.register_presets(), "no ContourExt means no registration, not a crash")
	mock.install_contour_ext()
end)

T.test("registration does not overwrite an existing preset of the same name", function()
	local OIH = fresh()
	local name = OIH.const.CONTOUR_PRESET[OIH.const.CATEGORY.PRIMARY]
	_G.ContourExt._types[name] = { priority = 9, marker = "someone else's" }
	OIH.contour.register_presets()
	T.eq(_G.ContourExt._types[name].marker, "someone else's", "existing preset left alone")
end)

T.test("our colour actually reaches the materials on a bare unit", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })

	OIH.contour.apply(unit, CAT.PRIMARY)
	local applied = unit._contour:applied_color()
	T.truthy(applied, "something is being drawn")
	T.near(applied.x, select(1, OIH.palette.rgb(CAT.PRIMARY)), 1e-6, "and it is our colour")
end)

T.test("our colour wins on a unit that already carries a vanilla preset", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()

	-- The engine applies only `_contour_list[1]`, and inserts after every entry
	-- whose priority is <= ours. A unit wearing `generic_interactable`
	-- (priority 2 -- hostage_trade, corpse_alarm_pager, revive all use it) is the
	-- case where a tied priority silently draws nothing.
	local unit = mock.unit({ key = "u1" })
	unit._contour:add("generic_interactable", false)

	T.truthy(OIH.contour.apply(unit, CAT.PRIMARY), "reported applied")
	T.eq(unit._contour:top_type(), OIH.const.CONTOUR_PRESET[CAT.PRIMARY], "ours is the applied preset")
	T.near(unit._contour:applied_color().x, select(1, OIH.palette.rgb(CAT.PRIMARY)), 1e-6,
		"our colour is what the materials get")
end)

T.test("our colour wins over the highest-priority vanilla preset", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	_G.ContourExt._types.deployable_selected = { priority = 1, unique = true }

	local unit = mock.unit({ key = "u1" })
	unit._contour:add("deployable_selected", false)

	OIH.contour.apply(unit, CAT.ESCAPE)
	T.eq(unit._contour:top_type(), OIH.const.CONTOUR_PRESET[CAT.ESCAPE], "priority 1 does not outrank us")
end)

T.test("releasing restores whatever preset the unit was wearing before", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	unit._contour:add("generic_interactable", false)

	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.release(unit)
	T.eq(unit._contour:top_type(), "generic_interactable", "vanilla preset is applied again")
end)

T.test("a failed add hands the contour override back", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()

	local unit = mock.unit({ key = "u1" })
	unit._contour.add = function() error("engine refused the contour") end

	T.falsy(OIH.contour.apply(unit, CAT.PRIMARY), "failure reported")
	T.falsy(unit._interaction._contour_override, "override handed back, so vanilla can still draw its outline")
	T.falsy(OIH.contour.owns(unit), "nothing left tracked")
end)

T.test("applying a highlight adds our preset with the category colour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })

	T.truthy(OIH.contour.apply(unit, CAT.PRIMARY), "applied")
	local preset = OIH.const.CONTOUR_PRESET[CAT.PRIMARY]
	T.truthy(unit._contour:has_id(preset), "preset present on the unit")
	local color = unit._contour:color_of(preset)
	local r = select(1, OIH.palette.rgb(CAT.PRIMARY))
	T.near(color.x, r, 1e-6, "category colour applied as an override")
end)

T.test("highlights are never network-synced", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	T.eq(unit._contour._sync_adds, 0, "no contour sync traffic is generated")
end)

T.test("applying takes the interaction's contour override and remembers the old value", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	T.truthy(unit._interaction._contour_override, "override taken so vanilla stops writing the materials")
end)

T.test("releasing restores the override and the vanilla contour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	local calls_before = unit._interaction._contour_calls

	T.truthy(OIH.contour.release(unit), "released")
	T.falsy(unit._interaction._contour_override, "override handed back")
	T.truthy(unit._interaction._contour_calls > calls_before, "vanilla contour restored")
	T.eq(unit._contour:preset_count(), 0, "our preset removed")
	T.falsy(OIH.contour.owns(unit), "no longer owned")
end)

T.test("an override set by someone else is preserved across our ownership", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	unit._interaction._contour_override = true

	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.release(unit)
	T.truthy(unit._interaction._contour_override, "the other owner's override is restored, not cleared")
end)

T.test("re-applying the same category recolours in place without re-adding", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	local adds = unit._contour._adds

	OIH.config:set("color_primary", { 0, 0, 1 })
	T.truthy(OIH.contour.apply(unit, CAT.PRIMARY), "re-applied")
	T.eq(unit._contour._adds, adds, "no second add, so no flicker")
	T.near(unit._contour:color_of(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]).z, 1, 1e-6, "new colour applied")
end)

T.test("changing category swaps the preset so a unit never wears two of ours", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.SECONDARY)
	OIH.contour.apply(unit, CAT.PRIMARY)

	T.falsy(unit._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.SECONDARY]), "old preset removed")
	T.truthy(unit._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]), "new preset present")
	T.eq(unit._contour:preset_count(), 1, "exactly one of ours")
end)

T.test("apply refuses an unknown category, a dead unit and a unit with no contour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	T.falsy(OIH.contour.apply(mock.unit({ key = "u1" }), "no_such_category"), "unknown category")
	T.falsy(OIH.contour.apply(nil, CAT.PRIMARY), "nil unit")
	T.falsy(OIH.contour.apply({ _alive = false }, CAT.PRIMARY), "destroyed unit")
	T.falsy(OIH.contour.apply(mock.unit({ key = "u2", contour = false }), CAT.PRIMARY), "no contour extension")
end)

T.test("release of an unowned unit is a harmless no-op", function()
	local OIH = fresh()
	OIH.contour.register_presets()
	T.falsy(OIH.contour.release(mock.unit({ key = "u1" })), "never owned")
	T.falsy(OIH.contour.release_key("nothing"), "unknown key")
end)

T.test("release_key works after the unit has been destroyed", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)

	unit._alive = false
	T.truthy(OIH.contour.release_key("u1"), "released by key")
	T.eq(OIH.contour.count(), 0, "no longer tracked")
end)

T.test("release_all drops every owned unit", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	OIH.contour.apply(mock.unit({ key = "u1" }), CAT.PRIMARY)
	OIH.contour.apply(mock.unit({ key = "u2" }), CAT.ESCAPE)
	T.eq(OIH.contour.count(), 2, "two owned")
	T.eq(OIH.contour.release_all(), 2, "both released")
	T.eq(OIH.contour.count(), 0, "none left")
end)

T.test("can_contour requires both a contour extension and a contour material", function()
	local OIH = fresh()
	T.truthy(OIH.contour.can_contour(mock.unit({ key = "a" })), "ordinary prop can be outlined")
	T.falsy(OIH.contour.can_contour(mock.unit({ key = "b", contour = false })), "no contour extension")
	T.falsy(OIH.contour.can_contour(mock.unit({ key = "c", materials = 0 })),
		"a mission interaction dummy has no renderable material")
	T.falsy(OIH.contour.can_contour(nil), "nil unit")
end)

T.test("selection paints the base game's white and unselection restores the category colour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.ESCAPE)
	local preset = OIH.const.CONTOUR_PRESET[CAT.ESCAPE]

	T.truthy(OIH.contour.set_selected(unit, true), "selection handled")
	local selected = unit._contour:color_of(preset)
	T.eq(selected.x, 1, "white while targeted")

	OIH.contour.set_selected(unit, false)
	local r = select(1, OIH.palette.rgb(CAT.ESCAPE))
	T.near(unit._contour:color_of(preset).x, r, 1e-6, "category colour restored")
end)

T.test("selection feedback can be switched off", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	OIH.config:set("preserve_selection_color", false)
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.ESCAPE)

	OIH.contour.set_selected(unit, true)
	local r = select(1, OIH.palette.rgb(CAT.ESCAPE))
	T.near(unit._contour:color_of(OIH.const.CONTOUR_PRESET[CAT.ESCAPE]).x, r, 1e-6,
		"the target keeps its category colour while targeted")
end)

T.test("with selection feedback off, a re-apply while aimed at still recolours", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	OIH.config:set("preserve_selection_color", false)

	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.set_selected(unit, true)

	-- A colour change from the options menu has to land even on the target the
	-- player happens to be looking at.
	OIH.config:set("color_primary", { 0, 0, 1 })
	OIH.contour.apply(unit, CAT.PRIMARY)
	T.near(unit._contour:applied_color().z, 1, 1e-6, "new colour applied, not suppressed by aim tracking")
end)

T.test("with selection feedback off, a re-add never paints the selected white", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	OIH.config:set("preserve_selection_color", false)

	-- A colour that differs from white in every channel, so the assertion can
	-- actually tell the two apart.
	OIH.config:set("color_escape", { 0.2, 0.3, 0.4 })
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.set_selected(unit, true)
	OIH.contour.apply(unit, CAT.ESCAPE)

	T.near(unit._contour:applied_color().z, 0.4, 1e-6,
		"category colour, not the vanilla selection white")
end)

T.test("turning selection feedback off mid-aim restores the category colour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	OIH.config:set("color_primary", { 0.2, 0.3, 0.4 })
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.set_selected(unit, true)
	T.eq(unit._contour:applied_color().z, 1, "white while aimed at")

	OIH.config:set("preserve_selection_color", false)
	OIH.contour.set_selected(unit, true)
	T.near(unit._contour:applied_color().z, 0.4, 1e-6,
		"the stale white is cleared rather than left on the unit")
end)

T.test("a re-apply while selected does not clobber the selection colour", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.contour.register_presets()
	local unit = mock.unit({ key = "u1" })
	OIH.contour.apply(unit, CAT.PRIMARY)
	OIH.contour.set_selected(unit, true)

	OIH.contour.apply(unit, CAT.PRIMARY)
	T.eq(unit._contour:color_of(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]).x, 1, "still white while targeted")
end)

T.test("selection on an unowned unit is ignored", function()
	local OIH = fresh()
	OIH.contour.register_presets()
	T.falsy(OIH.contour.set_selected(mock.unit({ key = "u1" }), true), "not ours, not our business")
end)
