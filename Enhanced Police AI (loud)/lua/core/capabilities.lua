-- Enhanced Police AI :: runtime feature detection
--
-- Every subsystem names the vanilla methods it hooks. A game update, a different
-- GroupAI state, or another mod that replaces one of those methods costs exactly
-- the subsystem that needed it -- never a crash, and never a hook installed
-- against a method that is not there.
--
-- The same table answers the user's toggles, so "the game cannot do this" and
-- "the user turned this off" arrive at the hook installer as one uniform answer.
--
-- probe() is pure: it inspects a globals-like table rather than reaching for _G,
-- so the whole matrix is verified headless.

local EPA = _G.EnhancedPoliceAI

local CAP = {}
EPA.capabilities = CAP

local function has_method(container, name)
	return type(container) == "table" and type(container[name]) == "function"
end

-- The methods each subsystem hooks. Adding a subsystem means adding a row here;
-- nothing else has to learn about its requirements.
CAP.REQUIREMENTS = {
	-- The assault cycle itself: the per-cycle analysis pass and the per-group
	-- decision it shapes. Without these there is no mod.
	cycle = {
		{ "GroupAIStateBesiege", "_assign_enemy_groups_to_assault" },
		{ "GroupAIStateBesiege", "_set_assault_objective_to_group" },
	},
	-- The phase gate: where the mod learns whether an assault is being pressed.
	phase = {
		{ "GroupAIStateBesiege", "_upd_assault_task" },
	},
	-- Grenade windows.
	suppression = {
		{ "GroupAIStateBesiege", "_chk_group_use_smoke_grenade" },
		{ "GroupAIStateBesiege", "_chk_group_use_flash_grenade" },
	},
	-- Per-assault reset.
	assault_lifecycle = {
		{ "GroupAIStateBesiege", "_begin_assault_task" },
	},
	-- Squad attrition, event-driven.
	attrition = {
		{ "GroupAIStateBesiege", "on_enemy_unregistered" },
	},
	-- Withdrawal, through vanilla's own retire path.
	regroup = {
		{ "GroupAIStateBesiege", "_assign_group_to_retire" },
	},
	-- Heist start/end.
	session = {
		{ "GroupAIStateBase", "on_simulation_started" },
		{ "GroupAIStateBase", "on_simulation_ended" },
	},
}

-- A subsystem the user can switch off maps to the config key that owns it. A
-- subsystem absent from this table is plumbing and is always on when available.
CAP.TOGGLES = {
	suppression = "suppression",
	regroup = "regroup",
}

function CAP.probe(globals)
	local subsystems = {}
	for name in pairs(CAP.REQUIREMENTS) do subsystems[name] = false end

	local result = { hooks = false, subsystems = subsystems, ok = false }
	if type(globals) ~= "table" then return result end

	-- The master switch is deliberately NOT checked here. probe() runs once per
	-- game launch from the BLT entry points, so consulting `enabled` at install
	-- time made it a one-way switch: a mod that started disabled could never
	-- install its hooks, and re-enabling it in the menu did nothing until a full
	-- game restart. The runtime gate in runtime/controller checks it every cycle,
	-- so a disabled mod already does nothing whatsoever.

	-- Without both hook kinds nothing can be installed, so nothing is claimed.
	local hooks = globals.Hooks
	result.hooks = has_method(hooks, "PreHook") and has_method(hooks, "PostHook")
	if not result.hooks then return result end

	for name, requirements in pairs(CAP.REQUIREMENTS) do
		local available = true

		local toggle = CAP.TOGGLES[name]
		if toggle and EPA.config and EPA.config.get(toggle) == false then
			available = false
		end

		if available then
			for _, req in ipairs(requirements) do
				if not has_method(globals[req[1]], req[2]) then
					available = false
					break
				end
			end
		end

		subsystems[name] = available
	end

	-- The cycle is the mod. With it unreachable there is nothing worth installing,
	-- whatever else the game still offers.
	result.ok = subsystems.cycle
	return result
end

function CAP.any(probe)
	if type(probe) ~= "table" or type(probe.subsystems) ~= "table" then return false end
	for _, available in pairs(probe.subsystems) do
		if available then return true end
	end
	return false
end

return CAP
