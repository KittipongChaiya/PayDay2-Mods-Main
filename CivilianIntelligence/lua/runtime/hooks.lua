-- Civilian Intelligence :: hook installation
--
-- Eleven SuperBLT hooks, and nothing else. Every one of them:
--   * is feature-detected -- a class or method this game build does not have is
--     logged and skipped, never fatal;
--   * CHAINS rather than replaces. Only PreHook/PostHook are used, so other mods
--     hooking the same civilian logic still run, in either order, unaffected. This
--     is the entirety of the mod's compatibility story;
--   * is wrapped so nothing can escape into engine code. These bodies execute in the
--     middle of a civilian's detection pass, inside a delayed callback the engine is
--     draining -- an error thrown here is a crash there, not a mod bug.
--
-- The bodies are one line each: all logic lives in runtime/controller and
-- runtime/actuator, so this file stays a wiring list that can be read against the
-- vanilla source.
--
-- Installation is split across two gameplay entry points because the classes appear at
-- different times: GroupAIStateBase exists at gamesetup, the CivilianLogic* classes
-- only once civilianbrain has been required.

local CI = _G.CivilianIntelligence
local U = CI.util

local H = {}
CI.hooks = H

-- Every hook id the mod can install. The tests iterate this, so a hook added without
-- a matching id here is a test failure rather than a silent gap.
H.IDS = {
	"CI_SimStarted",
	"CI_SimEnded",
	"CI_IdleAlertPre",
	"CI_IdleAlertPost",
	"CI_DetectionPost",
	"CI_FleeAlertPre",
	"CI_FleeEnterPre",
	"CI_FleeEnterPost",
	"CI_SurrenderAlertPre",
	"CI_IntimidatePre",
	"CI_IntimidatePost",
}

H._lifecycle = false
H._civilian = false

function H.reset()
	H._lifecycle, H._civilian = false, false
end

-- Install one hook. `kind` is "PreHook" or "PostHook". Returns true if it went in.
-- The body is wrapped in util.try so a fault inside the mod is a logged no-op rather
-- than an exception raised inside civilian AI.
local function attach(globals, kind, class_name, method, id, body)
	if type(globals) ~= "table" then return false end

	local hooks = globals.Hooks
	if type(hooks) ~= "table" then return false end

	local class = globals[class_name]
	if type(class) ~= "table" or type(class[method]) ~= "function" then
		CI.log:debug("skip %s:%s (not present in this game build)", class_name, method)
		return false
	end

	local ok = U.try(function()
		hooks[kind](hooks, class, method, id, function(...)
			U.try(body, ...)
		end)
	end)
	if not ok then
		CI.log:warn("could not hook %s:%s", class_name, method)
		return false
	end
	return true
end

-- The controller and actuator are resolved at call time, not captured at install
-- time: a half-loaded mod must degrade to vanilla rather than hold a stale reference
-- or raise on a nil upvalue.
local function controller() return CI.controller end
local function actuator() return CI.actuator end
local function submission() return CI.submission end

--============================================================================
-- lifecycle -- lib/setups/gamesetup
--============================================================================

function H.install_lifecycle(globals)
	if H._lifecycle then return false end

	local installed = 0
	local function count(done) if done then installed = installed + 1 end end

	count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_started",
		"CI_SimStarted", function() controller().on_simulation_started() end))
	count(attach(globals, "PostHook", "GroupAIStateBase", "on_simulation_ended",
		"CI_SimEnded", function() controller().on_simulation_ended() end))

	if installed == 0 then return false end
	H._lifecycle = true
	CI.log:info("%d lifecycle hooks installed", installed)
	return true
end

--============================================================================
-- civilian AI -- lib/units/civilians/civilianbrain
--============================================================================

function H.install_civilian(globals)
	if H._civilian then return false end
	if type(globals) ~= "table" then return false end

	local probe = CI.capabilities.probe(globals)
	if not probe.ok then
		CI.log:info("no civilian logic this build recognises; standing down")
		return false
	end

	local installed = 0
	local function count(done) if done then installed = installed + 1 end end

	-- IDLE. The pre hook observes the alert the civilian just heard; the post hook
	-- pushes out the escalation vanilla scheduled while it ran. Splitting them is
	-- what makes lever 1 possible at all: before the call there is nothing to delay,
	-- and after it the percept has already been folded in.
	count(attach(globals, "PreHook", "CivilianLogicIdle", "on_alert",
		"CI_IdleAlertPre", function(data, alert_data) controller().on_alert(data, alert_data) end))
	count(attach(globals, "PostHook", "CivilianLogicIdle", "on_alert",
		"CI_IdleAlertPost", function(data)
			actuator().hesitate_reaction(data, controller().intent_for(data))
		end))

	-- The detection pass has run and vanilla has chosen an attention object. This is
	-- where a sighting the engine verified becomes a memory.
	count(attach(globals, "PostHook", "CivilianLogicIdle", "_upd_detection",
		"CI_DetectionPost", function(data) controller().on_detection(data) end))

	-- FLEE. The alert hook observes; the enter hook is where both timing levers go,
	-- because CivilianLogicFlee.enter reads call_police_delay_t and schedules the
	-- run-away check in the same pass -- so a pre hook lands ahead of both.
	count(attach(globals, "PreHook", "CivilianLogicFlee", "on_alert",
		"CI_FleeAlertPre", function(data, alert_data) controller().on_alert(data, alert_data) end))
	count(attach(globals, "PreHook", "CivilianLogicFlee", "enter",
		"CI_FleeEnterPre", function(data)
			-- Lever 4 must land before enter calls schedule_run_away_clbk (:83).
			actuator().shift_evacuation(data, controller().intent_for(data))
		end))

	-- Lever 2 runs AFTER enter, because the callback it delays does not exist until
	-- enter has registered "civ_call_police"..key (:95-101). Writing
	-- data.call_police_delay_t from the pre hook instead was inert -- vanilla has
	-- already set it to t+20..30 in _delayed_alert_clbk (civilianlogicidle.lua:257).
	count(attach(globals, "PostHook", "CivilianLogicFlee", "enter",
		"CI_FleeEnterPost", function(data)
			actuator().hesitate_report(data, controller().intent_for(data))
		end))


	-- SURRENDER. The alert hook observes. The intimidate bracket scales exactly the
	-- submission that one shout conferred; vanilla's own signature is
	-- (ignore_this, params) with params[1] being the logic data.
	count(attach(globals, "PreHook", "CivilianLogicSurrender", "on_alert",
		"CI_SurrenderAlertPre", function(data, alert_data) controller().on_alert(data, alert_data) end))
	count(attach(globals, "PreHook", "CivilianLogicSurrender", "_delayed_intimidate_clbk",
		"CI_IntimidatePre", function(_ignore, params)
			-- params is {data, amount, aggressor_unit}; the amount is what vanilla is
			-- about to multiply by char_tweak.submission_intimidate.
			local data = U.get(params, 1)
			submission().capture_submission(U.get(data, "internal_data"), data, U.get(params, 2))
		end))
	count(attach(globals, "PostHook", "CivilianLogicSurrender", "_delayed_intimidate_clbk",
		"CI_IntimidatePost", function(_ignore, params)
			local data = U.get(params, 1)
			submission().scale_submission(U.get(data, "internal_data"), controller().intent_for(data))
		end))

	if installed == 0 then return false end
	H._civilian = true
	CI.log:info("%d civilian hooks installed", installed)
	return true
end

