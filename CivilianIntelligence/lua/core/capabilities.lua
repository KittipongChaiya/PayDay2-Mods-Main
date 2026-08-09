-- Civilian Intelligence :: runtime feature detection
--
-- Everything the mod does rests on a handful of vanilla functions existing. A game
-- update, a different civilian logic set, or another mod replacing one of them must
-- cost exactly the feature that needed it -- never a crash, and never a hook
-- installed against a method that is not actually there.
--
-- probe() is pure: it inspects a globals-like table rather than reaching for _G, so
-- the whole degradation matrix is verified headless.

local CI = _G.CivilianIntelligence

local CAP = {}
CI.capabilities = CAP

local function has_method(container, name)
	return type(container) == "table" and type(container[name]) == "function"
end

-- The methods each feature hooks. Adding a feature means adding a row here; nothing
-- else has to learn about its requirements.
--
-- `perception` is the foundation: it is where every alert a civilian legitimately
-- received enters the mod. Without it there is nothing to decide about, which is
-- why ok() below is defined in terms of it.
--
-- It names only the IDLE alert hook, deliberately. A civilian starts idle and that
-- is where its first perception and its escalation both happen, so it is the one
-- observation point the mod genuinely cannot work without. The flee and surrender
-- alert hooks are additional vantage points on the same civilian; each is
-- feature-detected individually at install time, so a build missing one loses that
-- vantage point rather than the whole mod.
CAP.REQUIREMENTS = {
	perception = {
		{ "CivilianLogicIdle", "on_alert" },
	},

	-- Lever 1: hesitate before escalating from idle to flee.
	react_delay = {
		{ "CivilianLogicIdle", "on_alert" },
		{ "EnemyManager", "reschedule_delayed_clbk" },
	},

	-- Lever 2: hesitate before reporting to the police.
	report_delay = {
		{ "CivilianLogicFlee", "enter" },
		{ "EnemyManager", "reschedule_delayed_clbk" },
	},

	-- Lever 4: spread the vanilla run-away timer around its own mean.
	evacuation = {
		{ "CivilianLogicFlee", "schedule_run_away_clbk" },
		{ "EnemyManager", "reschedule_delayed_clbk" },
	},

	-- Lever 5: personality in how readily intimidation is obeyed.
	compliance = {
		{ "CivilianLogicSurrender", "_delayed_intimidate_clbk" },
	},
}

-- Resolve one requirement against the globals table. A class the build does not
-- have, or a field that is present but is not callable, both count as absent.
local function satisfied(globals, requirements)
	for _, req in ipairs(requirements) do
		if not has_method(globals[req[1]], req[2]) then return false end
	end
	return true
end

function CAP.probe(globals)
	local features = {}
	for name in pairs(CAP.REQUIREMENTS) do features[name] = false end

	local result = { hooks = false, features = features, ok = false }
	if type(globals) ~= "table" then return result end

	-- Without both hook kinds nothing can be installed, so nothing is claimed. The
	-- mod only ever chains (PreHook/PostHook) -- it never overrides -- so a build
	-- offering just one of them is a build it cannot work with.
	local hooks = globals.Hooks
	result.hooks = has_method(hooks, "PreHook") and has_method(hooks, "PostHook")
	if not result.hooks then return result end

	for name, requirements in pairs(CAP.REQUIREMENTS) do
		features[name] = satisfied(globals, requirements)
	end

	-- Perception is the mod. With no way to observe what a civilian heard or saw
	-- there is nothing to reason about, whatever else the game still offers.
	result.ok = features.perception
	return result
end

-- True when the probe found at least one usable feature.
function CAP.any(probe)
	if type(probe) ~= "table" or type(probe.features) ~= "table" then return false end
	for _, available in pairs(probe.features) do
		if available then return true end
	end
	return false
end
