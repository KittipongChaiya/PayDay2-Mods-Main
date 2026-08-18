-- Objective Intelligence Highlight :: presentation dispatch
--
-- Takes the registry's deltas and turns them into outline and marker calls. It
-- owns exactly one decision -- which of the two paths a target uses -- and that
-- decision is made from renderability alone, never from what the target means.
--
-- Marker count is capped separately from the target cap: outlines are free once
-- applied, but every marker is a live HUD panel and a screenful of them is worse
-- than useless. Targets that can be outlined are never affected by the cap.

local OIH = _G.ObjectiveIntel
local Log = OIH.log
local Guard = OIH.guard
local Config = OIH.config
local Contour = OIH.contour
local Waypoint = OIH.waypoint

OIH.presenter = OIH.presenter or {}
local Presenter = OIH.presenter

Presenter.CONTOUR = "contour"
Presenter.WAYPOINT = "waypoint"

-- Which path a unit should use. Called during candidate assembly so the answer
-- lands in the target record and the registry can treat a path switch as a
-- change like any other.
function Presenter.render_path(unit)
	if Contour.can_contour(unit) then return Presenter.CONTOUR end
	return Presenter.WAYPOINT
end

local function apply_one(target)
	if target.render == Presenter.CONTOUR then
		return Contour.apply(target.unit, target.category)
	end
	return Waypoint.apply(target.key, target.category, target.position)
end

local function release_one(target)
	if target.render == Presenter.CONTOUR then
		-- Released by key rather than by unit: a target is frequently removed
		-- precisely because its unit was destroyed, and `unit:key()` is not
		-- callable then.
		return Contour.release_key(target.key)
	end
	return Waypoint.release(target.key)
end

-- Apply a registry delta. Removals run first so a target that switched paths has
-- released its old presentation before the new one is applied.
function Presenter.apply(delta)
	if type(delta) ~= "table" then return end

	for _, target in ipairs(delta.removed or {}) do
		Guard.call("presenter.release", release_one, target)
	end

	for _, target in ipairs(delta.changed or {}) do
		local previous = target.previous
		if previous and previous.render ~= target.render then
			Guard.call("presenter.switch", release_one, previous)
		end
		Guard.call("presenter.change", apply_one, target)
	end

	for _, target in ipairs(delta.added or {}) do
		Guard.call("presenter.add", apply_one, target)
	end
end

-- Enforce the marker cap over the desired set, returning a new set rather than
-- editing the caller's. Which markers survive is nearest-first when a distance is
-- available, and by key otherwise, so the choice is always deterministic.
--
-- Outlines are never affected: they cost nothing once applied, whereas every
-- marker is a live HUD panel.
function Presenter.limit_markers(desired)
	if type(desired) ~= "table" then return desired end
	local limit = Config:get("waypoint_limit")

	local markers = {}
	for key, target in pairs(desired) do
		if target.render == Presenter.WAYPOINT then markers[#markers + 1] = key end
	end

	if #markers <= limit then return desired end

	table.sort(markers, function(a, b)
		local da = desired[a].distance or math.huge
		local db = desired[b].distance or math.huge
		if da ~= db then return da < db end
		return tostring(a) < tostring(b)
	end)

	local cut = {}
	for i = limit + 1, #markers do cut[markers[i]] = true end

	local kept = {}
	for key, target in pairs(desired) do
		if not cut[key] then kept[key] = target end
	end

	Log:debug("marker limit %d reached; %d further marker(s) not shown", limit, #markers - limit)
	return kept
end

-- Undo everything currently presented. Used on teardown, on the master switch,
-- and before a full rebuild.
function Presenter.clear()
	local outlines = Contour.release_all()
	local markers = Waypoint.release_all()
	if outlines > 0 or markers > 0 then
		Log:debug("cleared %d outline(s) and %d marker(s)", outlines, markers)
	end
end

function Presenter.stats()
	return { outlines = Contour.count(), markers = Waypoint.count() }
end

return Presenter
