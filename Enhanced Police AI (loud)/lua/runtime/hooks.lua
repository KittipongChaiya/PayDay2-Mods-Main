-- Enhanced Police AI :: hook installation
--
-- Five SuperBLT hooks, and nothing else. Every one of them:
--
--   * is feature-detected through the capability probe -- a class or method this
--     game build does not have, or a subsystem the user switched off, is skipped
--     and logged, never fatal;
--   * chains rather than replaces. Only PreHook and PostHook are used, so other
--     mods hooking the same methods still run, in either order, unaffected. No
--     vanilla function is overwritten anywhere in this mod;
--   * is wrapped so nothing can escape into engine code. These bodies execute in
--     the middle of the assault cycle; an error thrown here is a crash there.
--
-- There is no per-frame hook. All of the mod's work rides the AI director's own
-- queued task (groupaistatebesiege.lua:76), which runs about every two seconds --
-- so there is nothing to poll and no update loop to own.
--
-- The bodies are one line each; all logic lives in runtime/controller.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util
-- Resolved at call time; see the note in tactics/coordination.lua.
local function CT() return EPA.controller end

local H = {}
EPA.hooks = H

H._installed = false

-- Every hook id the mod can install. Tests iterate this, so a hook added without
-- a matching id here is a test failure rather than a silent gap.
H.IDS = {
	"EPA_AssaultTaskPre",
	"EPA_AssignGroupsPre",
	"EPA_BeginAssaultPost",
	"EPA_SimStarted",
	"EPA_SimEnded",
}

-- Install one hook. `kind` is "PreHook" or "PostHook". Returns true if it went in.
-- The body is wrapped in util.try so a fault inside the mod is a logged no-op
-- rather than an exception raised inside GroupAIStateBesiege.
local function attach(globals, kind, class_name, method, id, body)
	local hooks = globals.Hooks
	local class = globals[class_name]
	if type(class) ~= "table" or type(class[method]) ~= "function" then
		EPA.log:debug("skip %s:%s (not present in this game build)", class_name, method)
		return false
	end

	local ok = U.try(function()
		hooks[kind](hooks, class, method, id, function(...)
			U.try(body, ...)
		end)
	end)
	if not ok then
		EPA.log:warn("could not hook %s:%s", class_name, method)
		return false
	end
	return true
end

-- Four hooks were removed after the audit traced each one to the source:
--
--   _set_assault_objective_to_group (Post) fed adaptation from
--     objective.moving_out, which :2952 sets for ANY objective carrying an area,
--     so the signal was always true and adaptation saturated within two cycles;
--   the two grenade checks (Post) inferred "a grenade was spent" from
--     task_data.use_smoke == false, but :3517 early-returns on exactly that
--     condition -- so the window was re-armed on every no-op call and never
--     reopened. The mod records its own window when it opens one instead;
--   on_enemy_unregistered (Post) looked the dead unit up in group.units, but
--     GroupAIStateBase had already removed it via _remove_group_member (:1484),
--     so it never matched. Squad strength is counted from the snapshot every
--     cycle, which is where it actually came from all along.

function H.install(globals)
	if H._installed then return false end
	if type(globals) ~= "table" then return false end

	local probe = EPA.capabilities.probe(globals)
	if not probe.ok then
		EPA.log:info("no usable assault decision layer in this game build; standing down")
		return false
	end

	local subs = probe.subsystems
	local installed = 0
	local function count(done) if done then installed = installed + 1 end end

	-- Fires on every director tick, including ticks with no assault running --
	-- which is exactly why it is here. It is how the mod notices the assault has
	-- ended and puts back everything it edited.
	if subs.phase then
		count(attach(globals, "PreHook", "GroupAIStateBesiege", "_upd_assault_task",
			"EPA_AssaultTaskPre", function(state) CT().tick(state) end))
	end

	-- The analysis pass. Runs immediately before vanilla walks the squads and
	-- decides for each one, so the state it reads is the state the mod just shaped.
	count(attach(globals, "PreHook", "GroupAIStateBesiege", "_assign_enemy_groups_to_assault",
		"EPA_AssignGroupsPre", function(state) CT().cycle(state) end))

	if subs.assault_lifecycle then
		count(attach(globals, "PostHook", "GroupAIStateBesiege", "_begin_assault_task",
			"EPA_BeginAssaultPost", function(state) CT().on_assault_begin(state) end))
	end

	if subs.session then
		count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_started",
			"EPA_SimStarted", function() CT().on_session_start() end))
		count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_ended",
			"EPA_SimEnded", function() CT().on_session_end() end))
	end

	if installed == 0 then return false end

	H._installed = true
	EPA.log:info("%d hooks installed", installed)
	return true
end

return H
