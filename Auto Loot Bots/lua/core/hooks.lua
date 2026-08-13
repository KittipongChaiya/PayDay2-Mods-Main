-- Auto Loot Bots :: vanilla event hooks (engine -> ALB event bus)
--
-- Translates low-frequency vanilla game calls into ALB events so the system can
-- react to state changes instead of polling for them. Each hook is:
--   * feature-detected -- a missing class/method is skipped, never fatal, so the
--     mod stays robust across game versions and alongside other mods;
--   * guarded          -- installation and every callback are pcall-wrapped;
--   * queued           -- callbacks only enqueue an event (events:queue) and
--     return, so we never run planning logic re-entrantly inside engine code.
--
-- install() is idempotent and is called once per session from the controller the
-- first time a heist is active, when all these classes are guaranteed loaded.
-- The v3 phases subscribe to these events; Phase 0 ships the low-frequency core
-- set (alarm + secure) and later phases extend it (downs, mission elements, ...).

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger

ALB.hooks = ALB.hooks or {}
local H = ALB.hooks
H._installed = H._installed or false

-- PostHook class_name:method under `id`, calling fn after the original. Returns
-- true if the hook was installed. Safe if the class/method/Hooks is absent.
local function post(class_name, method, id, fn)
	if not rawget(_G, "Hooks") then return false end
	local cls = rawget(_G, class_name)
	if not cls or not cls[method] then
		L:debug(L.SUB.hooks, nil, "skip %s:%s (not present in this game build)", class_name, method)
		return false
	end
	local ok = pcall(function()
		Hooks:PostHook(cls, method, id, function(...) fn(...) end)
	end)
	if not ok then L:warn(L.SUB.hooks, nil, "failed to hook %s:%s", class_name, method) end
	return ok
end

function H:install()
	if self._installed then return end
	self._installed = true
	local E = ALB.events

	-- Alarm raised -- the heist has gone loud.
	post("GroupAIStateBase", "on_enemy_weapons_hot", "AutoLootBots_WeaponsHot", function()
		if E then E:queue("alarm_state_changed", { loud = true }) end
	end)

	-- A bag's value was secured at a drop-off. Signature (host + clients):
	-- LootManager:secure(carry_id, multiplier_level, silent, peer_id)
	post("LootManager", "secure", "AutoLootBots_LootSecured", function(_self, carry_id)
		if E then E:queue("bag_secured", { carry_id = carry_id }) end
	end)

	-- Objective transitions -- low frequency; they signal that the active
	-- objective (and therefore which secure locations / drop-offs are in play)
	-- may have changed, so mission analysis re-enumerates on the next scan.
	local function objective_evt(kind)
		return function(_self, id)
			if E then E:queue("objective_changed", { id = id, kind = kind }) end
		end
	end
	post("ObjectivesManager", "activate_objective", "AutoLootBots_ObjActivate", objective_evt("activate"))
	post("ObjectivesManager", "complete_objective", "AutoLootBots_ObjComplete", objective_evt("complete"))
	post("ObjectivesManager", "remove_objective", "AutoLootBots_ObjRemove", objective_evt("remove"))

	-- v5.8: focus-fire attention override. Failure is survivable and logged --
	-- the brain's positioning still works, bots just aim vanilla.
	if ALB.targeting and ALB.targeting.install then
		local ok = ALB.util.try(function() return ALB.targeting.install() end,
			"targeting hook install")
		if not ok then
			ALB.logger:info(ALB.logger.SUB.combat, nil,
				"focus-fire hook unavailable; vanilla target selection stays")
		end
	end

	L:info(L.SUB.hooks, nil, "vanilla event hooks installed")
end
