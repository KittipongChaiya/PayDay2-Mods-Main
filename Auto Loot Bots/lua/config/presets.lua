-- Auto Loot Bots :: behaviour presets (v3)
--
-- One-click tuning bundles so users don't have to understand 30 individual
-- settings. Applying a preset just calls ALB:set_setting for each key it defines
-- (so values are validated, persisted, and broadcast as settings_changed like any
-- other change); keys a preset omits are left as they are. Every key used here is
-- a real DEFAULTS key, so presets can never introduce an unknown setting.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger

ALB.presets = ALB.presets or {}
local P = ALB.presets

-- Display order for the menu.
P.order = { "balanced", "aggressive", "cautious", "stealth", "performance" }

P.defs = {
	-- Restore the tuned, all-round defaults.
	balanced = {
		scan_interval = 0.4, max_looters = 0,
		w_value = 0.6, w_efficiency = 0.6, w_distance = 1.0, w_mission = 1.5,
		w_escape = 0.8, w_danger = 1.0, w_congestion = 0.5,
		use_optimal_assignment = true, predictive_defer = true, danger_avoidance = true,
		persistent_carry = false, enable_staging = false, enable_relay = false,
		behavior_assist_combat = false, behavior_escort = false, behavior_clear_path = false,
	},
	-- Maximise loot throughput: value-hungry, grab now, push through, use every trick.
	aggressive = {
		max_looters = 0, w_value = 2.0, w_efficiency = 1.2, w_distance = 0.7, w_mission = 2.0,
		w_escape = 1.0, w_congestion = 0.3, use_optimal_assignment = true, predictive_defer = false,
		persistent_carry = true, enable_staging = true, enable_relay = true, danger_avoidance = false,
	},
	-- Safety first: avoid danger, keep a strong revive/guard posture, don't overreach.
	-- v5.7: no longer switches on `behavior_escort`. Escorting is a combat decision
	-- and is deprecated; a preset that turned it on would be quietly re-enabling
	-- the one category the mod stopped owning. Caution is now expressed the way it
	-- always should have been -- through route risk and survival -- and the survival
	-- behaviours it relies on are on by default anyway.
	cautious = {
		w_danger = 2.5, w_distance = 1.2, danger_avoidance = true, persistent_carry = false,
		revive_priority = true, revive_range = 3500, predictive_defer = true,
		behavior_hold_cover = true, behavior_regroup = true,
		combat_suspend_logistics = true, interaction_danger_pause = true,
		enable_staging = false, enable_relay = false,
	},
	-- Stealth focus: prioritise objective bags and valuables, stay responsive and quiet.
	stealth = {
		stealth_enabled = true, loud_enabled = true, w_mission = 2.5, w_value = 1.0,
		w_distance = 1.0, danger_avoidance = true, scan_interval = 0.3, predictive_defer = true,
		enable_relay = false, enable_staging = false,
	},
	-- Lightest CPU: slower scans, greedy assignment, no extras.
	performance = {
		scan_interval = 0.8, use_optimal_assignment = false, predictive_defer = false,
		enable_profiler = false, debug_overlay = false, enable_staging = false, enable_relay = false,
		behavior_assist_combat = false, behavior_escort = false, behavior_clear_path = false,
	},
}

-- Apply a preset by name. Returns true on success, false for an unknown preset.
function P.apply(name)
	local def = P.defs[name]
	if not def then return false end
	for k, v in pairs(def) do
		ALB:set_setting(k, v)
	end
	L:info(L.SUB.config, nil, "applied preset '%s'", name)
	return true
end
