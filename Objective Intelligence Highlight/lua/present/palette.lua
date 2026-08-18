-- Objective Intelligence Highlight :: category colours
--
-- The one place a category becomes a colour. Two engine types are needed for the
-- two presentation paths -- ContourExt wants a Vector3 of r,g,b, HUDManager wants
-- a Color -- and both are built here from the same configured triple so a target
-- cannot be one colour as an outline and another as a marker.
--
-- Values are read from config on every call rather than cached: colour changes
-- from the options menu must take effect on the next re-apply, and building a
-- Vector3 is far cheaper than the bookkeeping a cache would need.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Config = OIH.config

OIH.palette = OIH.palette or {}
local Palette = OIH.palette

-- Vanilla's selected-interactable white, reused when the player is looking
-- straight at one of our highlighted targets. Matching the base game here is
-- deliberate: selection feedback should feel like the game's, not like the mod's.
Palette.SELECTED = { 1, 1, 1 }

function Palette.rgb(category)
	local key = Config.CATEGORY_COLOR_KEY[category]
	if not key then return 1, 1, 1 end
	return Config:get_color(key)
end

-- ContourExt's `override_color`. Returns nil when the engine type is absent
-- (headless), which callers treat as "no override", not as an error.
function Palette.vector(category)
	local ctor = rawget(_G, "Vector3")
	if type(ctor) ~= "function" then return nil end
	local r, g, b = Palette.rgb(category)
	local ok, vector = pcall(ctor, r, g, b)
	if not ok then return nil end
	return vector
end

-- HUDManager's waypoint colour.
function Palette.color(category)
	local ctor = rawget(_G, "Color")
	if ctor == nil then return nil end
	local r, g, b = Palette.rgb(category)
	local ok, color = pcall(ctor, r, g, b)
	if not ok then return nil end
	return color
end

function Palette.selected_vector()
	local ctor = rawget(_G, "Vector3")
	if type(ctor) ~= "function" then return nil end
	local ok, vector = pcall(ctor, Palette.SELECTED[1], Palette.SELECTED[2], Palette.SELECTED[3])
	if not ok then return nil end
	return vector
end

-- The contour preset name for a category, or nil for an unknown category.
function Palette.preset(category)
	return C.CONTOUR_PRESET[category]
end

return Palette
