-- Objective Intelligence Highlight :: vanilla hooks
--
-- Every point where the base game tells us something changed. There is no polling
-- anywhere in this mod; this file is the entire input surface.
--
-- Each hook obeys the same three rules:
--
--   * feature-detected -- a class or method missing from this game build (or
--     removed by another mod) is skipped with a debug note, never fatal;
--   * chained -- everything is a SuperBLT PostHook, so the original runs first and
--     any other mod's hook on the same method is untouched;
--   * trivial -- a hook queues an event or sets a flag and returns. Real work
--     happens in the controller's update, outside any engine call stack.
--
-- Installation is idempotent and happens once per session, from the point where
-- the hooked classes are guaranteed to be loaded.

local OIH = _G.ObjectiveIntel
local Log = OIH.log
local Guard = OIH.guard
local Events = OIH.events
local State = OIH.mission_state

OIH.hooks = OIH.hooks or {}
local H = OIH.hooks

H._installed = H._installed or false

--============================================================================
-- installation helper
--============================================================================

local function post_table(class, label, method, id, fn)
	if not rawget(_G, "Hooks") then return false end
	if type(class) ~= "table" or class[method] == nil then
		Log:debug("skipping hook %s:%s (not present in this build)", label, method)
		return false
	end

	local ok = pcall(function()
		Hooks:PostHook(class, method, id, function(...) fn(...) end)
	end)
	if not ok then
		Log:warn("could not hook %s:%s", label, method)
	end
	return ok
end

local function post(class_name, method, id, fn)
	return post_table(rawget(_G, class_name), class_name, method, id, fn)
end

-- Hook the first of several candidate classes that actually carries the method.
--
-- Needed for methods that are inherited rather than defined: which table a call
-- resolves through depends on where CoreClass.override_class had got to when the
-- element classes were created. Hooking the first available candidate (rather
-- than all of them) keeps the event from being raised twice when two candidates
-- turn out to be on the same inheritance chain.
local function post_first(candidates, method, id, fn)
	for _, candidate in ipairs(candidates) do
		if post_table(candidate.class, candidate.label, method, id, fn) then
			return true
		end
	end
	Log:debug("no class available for %s; skipping", method)
	return false
end

--============================================================================
-- events
--============================================================================

H.EVENT = {
	UNIT_ADDED = "interactable_added",
	UNIT_REMOVED = "interactable_removed",
	INTERACTION_CHANGED = "interaction_changed",
	OBJECTIVES_CHANGED = "objectives_changed",
	ELEMENT_TOGGLED = "element_toggled",
}

-- Subscribe the controller to everything the hooks raise. Separated from
-- installation so the wiring is visible in one place and testable without the
-- engine.
function H:subscribe(controller)
	Events:on(H.EVENT.UNIT_ADDED, "oih", function(data)
		controller:note_unit_added(data.unit)
	end)
	Events:on(H.EVENT.UNIT_REMOVED, "oih", function(data)
		controller:note_unit_removed(data.unit)
	end)
	Events:on(H.EVENT.INTERACTION_CHANGED, "oih", function()
		controller:mark_dirty("interaction state changed")
	end)
	Events:on(H.EVENT.ELEMENT_TOGGLED, "oih", function(data)
		controller:note_element_state_changed(data and data.element_id or nil)
	end)
	Events:on(H.EVENT.OBJECTIVES_CHANGED, "oih", function()
		-- Read the manager's own tables rather than replaying the transition: the
		-- post-hook runs after ObjectivesManager has settled, and its public
		-- accessors then describe exactly what the player is being asked to do.
		local manager = Guard.manager("objectives")
		if not manager then return end
		local active_ok, active = Guard.invoke(manager, "get_active_objectives")
		local done_ok, completed = Guard.invoke(manager, "get_completed_objectives")
		if State:snapshot(active_ok and active or nil, done_ok and completed or nil) then
			controller:mark_dirty("objectives changed")
		end
	end)
end

--============================================================================
-- installation
--============================================================================

function H:install()
	if self._installed then return false end
	self._installed = true

	local installed = 0
	local function count(ok) if ok then installed = installed + 1 end end

	-- Membership of the live interactable set. This is the authoritative registry
	-- of ACTIVE interactables, and on a client it is kept correct by the vanilla
	-- `interaction_set_active` network message -- so watching it needs no
	-- networking of our own.
	count(post("ObjectInteractionManager", "add_unit", "OIH_InteractAdd", function(_, unit)
		Events:queue(H.EVENT.UNIT_ADDED, { unit = unit })
	end))
	count(post("ObjectInteractionManager", "remove_unit", "OIH_InteractRemove", function(_, unit)
		Events:queue(H.EVENT.UNIT_REMOVED, { unit = unit })
	end))

	-- An interaction being activated, deactivated or retweaked changes both
	-- whether it is exposed and how it classifies.
	count(post("BaseInteractionExt", "set_active", "OIH_SetActive", function()
		Events:queue(H.EVENT.INTERACTION_CHANGED, nil)
	end))
	count(post("BaseInteractionExt", "set_tweak_data", "OIH_SetTweak", function()
		Events:queue(H.EVENT.INTERACTION_CHANGED, nil)
	end))

	-- Selection feedback. Because we hold the interaction's contour override while
	-- a target is highlighted, vanilla can no longer flash it white on its own.
	-- These two hooks reproduce that, and are the only ones that act immediately
	-- rather than queueing -- they are pure presentation, touch a single unit, and
	-- must land in the same frame as the player's aim.
	count(post("BaseInteractionExt", "selected", "OIH_Selected", function(interaction)
		Guard.call("hooks.selected", function()
			OIH.contour.set_selected(interaction._unit, true)
		end)
	end))
	count(post("BaseInteractionExt", "unselect", "OIH_Unselect", function(interaction)
		Guard.call("hooks.unselect", function()
			OIH.contour.set_selected(interaction._unit, false)
		end)
	end))

	-- Objective transitions. Only the primitives are hooked: the compound
	-- operations (`complete_and_activate_objective`, `remove_and_activate_objective`,
	-- `update_objective`) are implemented in terms of these, so hooking them too
	-- would only duplicate work.
	for _, method in ipairs({
		"activate_objective",
		"activate_objective_countdown",
		"complete_objective",
		"complete_objective_countdown",
		"remove_objective",
	}) do
		count(post("ObjectivesManager", method, "OIH_Obj_" .. method, function()
			Events:queue(H.EVENT.OBJECTIVES_CHANGED, nil)
		end))
	end

	-- Mission elements being enabled or disabled -- the gate state the exposure
	-- rules are built on. Every element inherits `set_enabled` from the mission
	-- script element base, so one hook covers ElementToggle, trigger-time
	-- exhaustion and save-game restoration alike.
	--
	-- Two candidates because `CoreClass.override_class` re-parents the element
	-- classes onto the lib base at load, and which table a given class resolves
	-- through depends on whether it was created before or after that ran.
	local core_module = rawget(_G, "CoreMissionScriptElement")
	count(post_first({
		{ class = rawget(_G, "MissionScriptElement"), label = "MissionScriptElement" },
		{
			class = type(core_module) == "table" and core_module.MissionScriptElement or nil,
			label = "CoreMissionScriptElement.MissionScriptElement",
		},
	}, "set_enabled", "OIH_ElementEnabled", function(element)
		-- The post-call receives the original's arguments, so `element` is the
		-- mission element itself. Its id is what tells the controller whether the
		-- element index is still complete.
		Events:queue(H.EVENT.ELEMENT_TOGGLED, {
			element_id = type(element) == "table" and rawget(element, "_id") or nil,
		})
	end))

	Log:info("installed %d vanilla hook(s)", installed)
	return true
end

return H
