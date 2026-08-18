-- Objective Intelligence Highlight :: HUD marker presentation

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh(hud_opts)
	local hud = mock.hud_manager(hud_opts)
	mock.install_engine({ managers = { hud = hud } })
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("present/palette.lua")
	mock.load("present/waypoint.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.guard.reset_reports()
	OIH.waypoint._owned = {}
	mock.clear_log()
	return OIH, hud
end

local CAT

T.test("marker ids are namespaced so a mission's own waypoints are never touched", function()
	local OIH = fresh()
	local id = OIH.waypoint.id_for("u1")
	T.eq(id:sub(1, #OIH.const.WAYPOINT_PREFIX), OIH.const.WAYPOINT_PREFIX, "prefixed")
	T.truthy(id:find("u1", 1, true), "key retained for identification")
end)

T.test("applying creates a marker at the target's own position", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	local position = _G.Vector3(100, 200, 300)

	T.truthy(OIH.waypoint.apply("u1", CAT.PRIMARY, position), "applied")
	T.eq(hud:count(), 1, "one marker")

	local data = hud._waypoints[OIH.waypoint.id_for("u1")].init_data
	T.eq(data.position, position, "the interaction's own world position, not a search result")
	T.eq(data.icon, OIH.const.WAYPOINT_ICON, "vanilla icon")
	T.truthy(data.distance, "distance shown")
end)

T.test("markers are excluded from savegames and host migration", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0))

	-- HUDManager:save copies init_data for every waypoint where `not no_sync`
	-- (hudmanager.lua:2079-2085) and HUDManager:load re-adds them. Without this
	-- flag the mod's markers come back as orphans that nothing can recolour or
	-- remove, on a peer's HUD after migration.
	T.truthy(hud._waypoints[OIH.waypoint.id_for("u1")].init_data.no_sync,
		"the marker opts out of HUD save/sync")
end)

T.test("the marker carries the target's category colour", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("color_escape", { 0.9, 0.2, 0.1 })
	OIH.waypoint.apply("u1", CAT.ESCAPE, _G.Vector3(0, 0, 0))

	local entry = hud._waypoints[OIH.waypoint.id_for("u1")]
	T.near(entry.init_data.color.r, 0.9, 1e-6, "arrow and distance tinted")
	T.near(entry.bitmap._color.r, 0.9, 1e-6, "icon tinted to match")
end)

T.test("a marker inherits the same colour the outline would have used", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.COLLECTIBLE, _G.Vector3(0, 0, 0))
	local r = select(1, OIH.palette.rgb(CAT.COLLECTIBLE))
	T.near(hud._waypoints[OIH.waypoint.id_for("u1")].init_data.color.r, r, 1e-6,
		"category semantics survive the change of rendering path")
end)

T.test("re-applying updates the marker in place", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.SECONDARY, _G.Vector3(0, 0, 0))
	OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(5, 5, 5))

	T.eq(hud:count(), 1, "still one marker")
	local data = hud._waypoints[OIH.waypoint.id_for("u1")].init_data
	T.eq(data.position.x, 5, "position updated")
	T.near(data.color.r, select(1, OIH.palette.rgb(CAT.PRIMARY)), 1e-6, "colour updated")
end)

T.test("releasing removes the marker", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0))
	T.truthy(OIH.waypoint.owns("u1"), "owned")

	T.truthy(OIH.waypoint.release("u1"), "released")
	T.eq(hud:count(), 0, "marker gone")
	T.falsy(OIH.waypoint.owns("u1"), "no longer owned")
	T.falsy(OIH.waypoint.release("u1"), "releasing twice is a no-op")
end)

T.test("release_all clears everything we put on the HUD", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0))
	OIH.waypoint.apply("u2", CAT.ESCAPE, _G.Vector3(1, 1, 1))
	T.eq(OIH.waypoint.count(), 2, "two markers")

	T.eq(OIH.waypoint.release_all(), 2, "both released")
	T.eq(hud:count(), 0, "HUD clean")
end)

T.test("the fallback can be switched off entirely", function()
	local OIH, hud = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("use_waypoint_fallback", false)
	T.falsy(OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0)), "declined")
	T.eq(hud:count(), 0, "nothing added")
end)

T.test("a missing position or HUD manager is declined, not fatal", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	T.falsy(OIH.waypoint.apply("u1", CAT.PRIMARY, nil), "no position")

	_G.managers.hud = nil
	T.falsy(OIH.waypoint.apply("u2", CAT.PRIMARY, _G.Vector3(0, 0, 0)), "no HUD manager yet")
end)

T.test("a HUD that rejects the marker is handled", function()
	local OIH = fresh({ fail_add = true })
	CAT = OIH.const.CATEGORY
	T.falsy(OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0)), "failure reported")
	T.falsy(OIH.waypoint.owns("u1"), "nothing recorded as owned")
end)

T.test("a HUD that cannot return waypoint data still gets a working marker", function()
	local OIH, hud = fresh({ no_waypoint_data = true })
	CAT = OIH.const.CATEGORY
	T.truthy(OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0)), "marker created")
	T.eq(hud:count(), 1, "present on the HUD; only the icon tint is lost")
end)

T.test("releasing after the HUD has gone away still forgets the marker", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.waypoint.apply("u1", CAT.PRIMARY, _G.Vector3(0, 0, 0))
	_G.managers.hud = nil
	T.truthy(OIH.waypoint.release("u1"), "released")
	T.eq(OIH.waypoint.count(), 0, "internal state clean, so a later heist does not inherit it")
end)
