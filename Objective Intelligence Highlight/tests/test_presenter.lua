-- Objective Intelligence Highlight :: presentation dispatch

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	local hud = mock.hud_manager()
	mock.install_engine({ managers = { hud = hud } })
	mock.install_contour_ext()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("registry.lua")
	mock.load("present/palette.lua")
	mock.load("present/contour.lua")
	mock.load("present/waypoint.lua")
	mock.load("present/presenter.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.guard.reset_reports()
	OIH.contour.register_presets()
	OIH.registry:reset()
	mock.clear_log()
	return OIH, hud
end

local CAT

local function contour_target(key, category, unit)
	return {
		key = key,
		unit = unit,
		category = category,
		render = "contour",
		pos_key = "0/0/0",
	}
end

local function marker_target(key, category, distance)
	return {
		key = key,
		category = category,
		render = "waypoint",
		position = _G.Vector3(0, 0, 0),
		pos_key = "0/0/0",
		distance = distance,
	}
end

T.test("a renderable prop uses the outline path", function()
	local OIH = fresh()
	T.eq(OIH.presenter.render_path(mock.unit({ key = "u1" })), OIH.presenter.CONTOUR, "outline")
end)

T.test("a mission interaction dummy falls back to a marker", function()
	local OIH = fresh()
	local dummy = mock.unit({ key = "d1", materials = 0 })
	T.eq(OIH.presenter.render_path(dummy), OIH.presenter.WAYPOINT, "marker fallback")
end)

T.test("added targets are applied on their chosen path", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })
	OIH.presenter.apply(OIH.registry:apply({
		u1 = contour_target("u1", CAT.PRIMARY, unit),
		d1 = marker_target("d1", CAT.ESCAPE),
	}))

	T.truthy(unit._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]), "outline applied")
	T.eq(hud:count(), 1, "marker applied")
end)

T.test("removed targets are undone on their own path", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })
	OIH.presenter.apply(OIH.registry:apply({
		u1 = contour_target("u1", CAT.PRIMARY, unit),
		d1 = marker_target("d1", CAT.ESCAPE),
	}))
	OIH.presenter.apply(OIH.registry:apply({}))

	T.eq(unit._contour:preset_count(), 0, "outline removed")
	T.eq(hud:count(), 0, "marker removed")
end)

T.test("a category change recolours without dropping the highlight", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })
	OIH.presenter.apply(OIH.registry:apply({ u1 = contour_target("u1", CAT.SECONDARY, unit) }))
	OIH.presenter.apply(OIH.registry:apply({ u1 = contour_target("u1", CAT.PRIMARY, unit) }))

	T.truthy(unit._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]), "new category applied")
	T.eq(unit._contour:preset_count(), 1, "exactly one highlight")
end)

T.test("switching rendering path releases the old presentation first", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })

	OIH.presenter.apply(OIH.registry:apply({ u1 = contour_target("u1", CAT.PRIMARY, unit) }))
	T.eq(unit._contour:preset_count(), 1, "outlined")

	local switched = marker_target("u1", CAT.PRIMARY)
	OIH.presenter.apply(OIH.registry:apply({ u1 = switched }))
	T.eq(unit._contour:preset_count(), 0, "outline released on the switch")
	T.eq(hud:count(), 1, "marker took over")
end)

T.test("a failure on one target does not stop the rest of the delta", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local good = mock.unit({ key = "u2" })
	local exploding = { _alive = true, key = function() error("unit exploded") end }

	OIH.presenter.apply({
		added = {
			{ key = "u1", unit = exploding, category = CAT.PRIMARY, render = "contour" },
			contour_target("u2", CAT.PRIMARY, good),
		},
		removed = {},
		changed = {},
	})
	T.truthy(good._contour:has_id(OIH.const.CONTOUR_PRESET[CAT.PRIMARY]), "the healthy target was still applied")
end)

T.test("apply tolerates a malformed or partial delta", function()
	local OIH = fresh()
	OIH.presenter.apply(nil)
	OIH.presenter.apply({})
	OIH.presenter.apply({ added = {} })
	T.truthy(true, "reaching here means nothing raised")
end)

T.test("the marker limit keeps the nearest markers and drops the rest", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("waypoint_limit", 2)

	local desired = {
		near = marker_target("near", CAT.PRIMARY, 100),
		mid = marker_target("mid", CAT.PRIMARY, 500),
		far = marker_target("far", CAT.PRIMARY, 900),
	}
	local kept = OIH.presenter.limit_markers(desired)

	T.truthy(kept.near, "nearest kept")
	T.truthy(kept.mid, "second nearest kept")
	T.eq(kept.far, nil, "furthest dropped")
	T.eq(T.count(desired), 3, "the caller's set is not edited")
end)

T.test("the marker limit never affects targets that can be outlined", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("waypoint_limit", 0)

	local unit = mock.unit({ key = "u1" })
	local desired = {
		u1 = contour_target("u1", CAT.PRIMARY, unit),
		d1 = marker_target("d1", CAT.PRIMARY, 10),
	}
	local kept = OIH.presenter.limit_markers(desired)

	T.truthy(kept.u1, "outline target untouched by the marker cap")
	T.eq(kept.d1, nil, "marker dropped")
end)

T.test("markers without a distance are ordered stably by key", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("waypoint_limit", 1)
	local desired = {
		bbb = marker_target("bbb", CAT.PRIMARY),
		aaa = marker_target("aaa", CAT.PRIMARY),
	}
	local kept = OIH.presenter.limit_markers(desired)
	T.truthy(kept.aaa, "deterministic survivor")
	T.eq(kept.bbb, nil, "the other dropped")
end)

T.test("a marker set within the limit is left alone", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("waypoint_limit", 8)
	local desired = { a = marker_target("a", CAT.PRIMARY, 1) }
	T.eq(T.count(OIH.presenter.limit_markers(desired)), 1, "untouched")
	T.eq(OIH.presenter.limit_markers(nil), nil, "malformed input passes through")
end)

T.test("clear undoes every outline and marker", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })
	OIH.presenter.apply(OIH.registry:apply({
		u1 = contour_target("u1", CAT.PRIMARY, unit),
		d1 = marker_target("d1", CAT.ESCAPE),
	}))

	OIH.presenter.clear()
	T.eq(unit._contour:preset_count(), 0, "outline gone")
	T.eq(hud:count(), 0, "marker gone")
	T.eq(OIH.presenter.stats().outlines, 0, "nothing tracked")
	T.eq(OIH.presenter.stats().markers, 0, "nothing tracked")
end)

T.test("a target whose unit was destroyed is still released cleanly", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local unit = mock.unit({ key = "u1" })
	OIH.presenter.apply(OIH.registry:apply({ u1 = contour_target("u1", CAT.PRIMARY, unit) }))

	unit._alive = false
	OIH.presenter.apply(OIH.registry:apply({}))
	T.eq(OIH.presenter.stats().outlines, 0, "released by key, not by calling into a dead unit")
end)
