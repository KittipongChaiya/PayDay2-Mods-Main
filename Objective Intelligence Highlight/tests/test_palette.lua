-- Objective Intelligence Highlight :: category colours

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("present/palette.lua")
	return OIH
end

T.test("every category resolves to its configured colour", function()
	local OIH = fresh()
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local key = OIH.config.CATEGORY_COLOR_KEY[category]
		local want_r, want_g, want_b = OIH.config:get_color(key)
		local r, g, b = OIH.palette.rgb(category)
		T.eq(r, want_r, category .. " r")
		T.eq(g, want_g, category .. " g")
		T.eq(b, want_b, category .. " b")
	end
end)

T.test("categories have visually distinct colours", function()
	local OIH = fresh()
	local seen = {}
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local r, g, b = OIH.palette.rgb(category)
		local key = string.format("%.2f/%.2f/%.2f", r, g, b)
		T.falsy(seen[key], category .. " has its own colour")
		seen[key] = true
	end
end)

T.test("an unknown category falls back to white rather than failing", function()
	local OIH = fresh()
	local r, g, b = OIH.palette.rgb("no_such_category")
	T.eq(r, 1, "r")
	T.eq(g, 1, "g")
	T.eq(b, 1, "b")
end)

T.test("the contour colour is a Vector3 built from the configuration", function()
	local OIH = fresh()
	OIH.config:set("color_primary", { 0.2, 0.4, 0.6 })
	local vector = OIH.palette.vector(OIH.const.CATEGORY.PRIMARY)
	T.truthy(mock.is_vec3(vector), "a real Vector3, not a bare table")
	T.near(vector.x, 0.2, 1e-6, "x")
	T.near(vector.y, 0.4, 1e-6, "y")
	T.near(vector.z, 0.6, 1e-6, "z")
end)

T.test("the marker colour is a Color built from the same configuration", function()
	local OIH = fresh()
	OIH.config:set("color_escape", { 0.9, 0.1, 0.2 })
	local color = OIH.palette.color(OIH.const.CATEGORY.ESCAPE)
	T.truthy(mock.is_color(color), "a real Color")
	T.near(color.r, 0.9, 1e-6, "r")
	T.near(color.g, 0.1, 1e-6, "g")
	T.near(color.b, 0.2, 1e-6, "b")
end)

T.test("outline and marker agree on the colour", function()
	local OIH = fresh()
	OIH.config:set("color_optional", { 0.11, 0.22, 0.33 })
	local vector = OIH.palette.vector(OIH.const.CATEGORY.OPTIONAL)
	local color = OIH.palette.color(OIH.const.CATEGORY.OPTIONAL)
	T.near(vector.x, color.r, 1e-6, "r matches")
	T.near(vector.y, color.g, 1e-6, "g matches")
	T.near(vector.z, color.b, 1e-6, "b matches")
end)

T.test("a colour change is picked up on the next call", function()
	local OIH = fresh()
	local before = OIH.palette.vector(OIH.const.CATEGORY.PRIMARY)
	OIH.config:set("color_primary", { 0, 0, 1 })
	local after = OIH.palette.vector(OIH.const.CATEGORY.PRIMARY)
	T.ne(before.z, after.z, "no stale cache between the menu and the outline")
	T.near(after.z, 1, 1e-6, "new value applied")
end)

T.test("engine types missing means nil, not an error", function()
	local OIH = fresh()
	local saved_vector, saved_color = _G.Vector3, _G.Color
	_G.Vector3, _G.Color = nil, nil
	T.eq(OIH.palette.vector(OIH.const.CATEGORY.PRIMARY), nil, "no Vector3 constructor")
	T.eq(OIH.palette.color(OIH.const.CATEGORY.PRIMARY), nil, "no Color constructor")
	T.eq(OIH.palette.selected_vector(), nil, "no selected colour either")
	_G.Vector3, _G.Color = saved_vector, saved_color
end)

T.test("the selected colour matches the base game's white", function()
	local OIH = fresh()
	local vector = OIH.palette.selected_vector()
	T.eq(vector.x, 1, "r")
	T.eq(vector.y, 1, "g")
	T.eq(vector.z, 1, "b")
end)

T.test("each category maps to its own namespaced contour preset", function()
	local OIH = fresh()
	local seen = {}
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		local preset = OIH.palette.preset(category)
		T.truthy(preset, category .. " has a preset")
		T.eq(preset:sub(1, #OIH.const.CONTOUR_PREFIX), OIH.const.CONTOUR_PREFIX, "namespaced")
		T.falsy(seen[preset], "preset names are unique")
		seen[preset] = true
	end
	T.eq(OIH.palette.preset("no_such_category"), nil, "unknown category has no preset")
end)
