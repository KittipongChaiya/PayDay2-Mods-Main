-- Objective Intelligence Highlight :: load smoke test
--
-- Loads every module in the order init.lua uses and checks the two properties
-- that matter before anything else can: the whole mod loads, and it puts exactly
-- one name into the global table.

local mock = _G.__OIH_mock
local T = _G.__OIH_T

T.test("every module loads in init order", function()
	mock.install_engine()
	mock.install_contour_ext()
	local OIH = mock.fresh()
	for _, rel in ipairs(mock.MODULES) do
		local ok, err = pcall(mock.load, rel)
		T.truthy(ok, "loading " .. rel .. " failed: " .. tostring(err))
	end
	T.truthy(OIH.controller, "the last module in the chain is present")
end)

T.test("loading pollutes exactly one global", function()
	mock.install_engine()
	mock.install_contour_ext()

	-- Start from a state where the namespace genuinely does not exist, so the
	-- check measures what loading adds rather than what an earlier test left.
	_G.ObjectiveIntel = nil

	local before = {}
	for key in pairs(_G) do before[key] = true end

	mock.load_all()

	local added = {}
	for key in pairs(_G) do
		if not before[key] then added[#added + 1] = key end
	end
	table.sort(added)

	T.eq(#added, 1, "exactly one new global (got: " .. table.concat(added, ", ") .. ")")
	T.eq(added[1], "ObjectiveIntel", "and it is the mod's namespace")
end)

T.test("every documented subsystem is reachable from the namespace", function()
	mock.install_engine()
	mock.install_contour_ext()
	local OIH = mock.load_all()

	for _, name in ipairs({
		"const", "log", "guard", "config", "events",
		"graph", "reachability", "mission_state",
		"classify_interaction", "classify_category", "visibility",
		"registry", "adapters",
		"palette", "contour", "waypoint", "presenter",
		"controller", "hooks", "selftest",
	}) do
		T.truthy(OIH[name], "missing subsystem: " .. name)
	end
end)

T.test("the version is set and looks like a release version", function()
	mock.install_engine()
	mock.install_contour_ext()
	mock.load_all()

	local text = mock.read_file("mod.txt")
	T.truthy(text, "mod.txt is readable")
	local fields = mock.json_strings(text)
	T.truthy(fields.version, "mod.txt declares a version")
	T.truthy(fields.version:match("^%d+%.%d+%.%d+$"), "version is semantic: " .. tostring(fields.version))
	T.eq(fields.name, "Objective Intelligence Highlight", "mod name")
end)

T.test("mod.txt hooks point at files that exist", function()
	mock.install_engine()
	local text = mock.read_file("mod.txt")
	for path in text:gmatch('"script_path"%s*:%s*"([^"]+)"') do
		T.truthy(mock.read_file(path), "hook script missing: " .. path)
	end
end)

T.test("a second load is a no-op rather than a re-initialisation", function()
	mock.install_engine()
	mock.install_contour_ext()
	local OIH = mock.load_all()

	OIH.config:set("waypoint_limit", 11)
	-- Re-running a module must not reset live state: init.lua guards the whole
	-- chain with `_loaded`, and each module guards its own table with `or {}`.
	mock.load("config.lua")
	T.eq(OIH.config:get("waypoint_limit"), 11, "settings survived a module reload")
end)

T.test("the mod loads without ContourExt present", function()
	mock.install_engine()
	mock.remove_contour_ext()
	local OIH = mock.load_all()
	T.falsy(OIH.contour.register_presets(), "registration declines cleanly")
	T.truthy(OIH.controller, "everything else still loaded")
	mock.install_contour_ext()
end)

T.test("the mod loads with no managers at all", function()
	mock.install_engine({ managers = {} })
	mock.install_contour_ext()
	local OIH = mock.load_all()
	T.eq(OIH.controller:seed_from_interaction_manager(), 0, "nothing to seed, no error")
	T.falsy(OIH.controller:try_build_graph(), "no mission manager yet, no error")
end)
