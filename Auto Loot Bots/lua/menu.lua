-- Auto Loot Bots :: options menu + localization
--
-- Hooked onto lib/managers/menumanager (loaded at boot). Registers a BLT mod
-- options page and the localized strings it uses. The whole menu is best-effort:
-- if anything here fails, the mod still runs perfectly on its saved/default
-- settings -- the menu is only a convenience for changing them in-game.

dofile(ModPath .. "lua/init.lua")

local ALB = _G.AutoLootBots
local menu_file = ModPath .. "menu/options.json"
local loc_file = ModPath .. "loc/english.txt"

-- Localized strings for the menu.
Hooks:Add("LocalizationManagerPostInit", "AutoLootBots_Localization", function(loc)
	pcall(function() loc:load_localization_file(loc_file) end)
end)

-- Build the options page. Callbacks live on MenuCallbackHandler (how the menu
-- system resolves item callbacks). Toggle items report "on"/"off"; sliders
-- report numbers.
Hooks:Add("MenuManagerInitialize", "AutoLootBots_MenuInit", function(menu_manager)
	local function on_toggle(key)
		return function(_, item)
			ALB:set_setting(key, item:value() == "on")
		end
	end
	local function on_number(key)
		return function(_, item)
			ALB:set_setting(key, tonumber(item:value()))
		end
	end

	MenuCallbackHandler.alb_set_enabled = on_toggle("enabled")
	MenuCallbackHandler.alb_set_stealth_enabled = on_toggle("stealth_enabled")
	MenuCallbackHandler.alb_set_loud_enabled = on_toggle("loud_enabled")
	MenuCallbackHandler.alb_set_respect_ai_carry = on_toggle("respect_ai_carry")
	MenuCallbackHandler.alb_set_exclude_special_bags = on_toggle("exclude_special_bags")
	MenuCallbackHandler.alb_set_revive_priority = on_toggle("revive_priority")
	MenuCallbackHandler.alb_set_persistent_carry = on_toggle("persistent_carry")
	MenuCallbackHandler.alb_set_scan_interval = on_number("scan_interval")
	MenuCallbackHandler.alb_set_max_looters = on_number("max_looters")
	MenuCallbackHandler.alb_set_revive_range = on_number("revive_range")
	MenuCallbackHandler.alb_set_log_level = on_number("log_level")

	MenuCallbackHandler.alb_set_min_bag_value = on_number("min_bag_value")

	-- v5: the hybrid brain. Grouped the way the menu presents them -- the two
	-- layers that change how bots act first, then the systems, then the read-only
	-- sensing layers (which issue nothing and are on by default).
	MenuCallbackHandler.alb_set_human_behavior = on_toggle("human_behavior")
	MenuCallbackHandler.alb_set_human_intensity = on_number("human_intensity")
	MenuCallbackHandler.alb_set_goal_arbitration = on_toggle("goal_arbitration")
	MenuCallbackHandler.alb_set_interaction_fsm = on_toggle("interaction_fsm")
	MenuCallbackHandler.alb_set_autonomous_recovery = on_toggle("autonomous_recovery")
	MenuCallbackHandler.alb_set_team_coordination = on_toggle("team_coordination")
	MenuCallbackHandler.alb_set_world_model = on_toggle("world_model")
	MenuCallbackHandler.alb_set_influence_map = on_toggle("influence_map")
	MenuCallbackHandler.alb_set_intent_prediction = on_toggle("intent_prediction")
	MenuCallbackHandler.alb_set_los_sampling = on_toggle("los_sampling")
	MenuCallbackHandler.alb_set_mission_planning = on_toggle("mission_planning")

	-- v2: behaviour priorities (weights) + toggles
	MenuCallbackHandler.alb_set_w_value = on_number("w_value")
	MenuCallbackHandler.alb_set_w_efficiency = on_number("w_efficiency")
	MenuCallbackHandler.alb_set_w_distance = on_number("w_distance")
	MenuCallbackHandler.alb_set_w_mission = on_number("w_mission")
	MenuCallbackHandler.alb_set_w_escape = on_number("w_escape")
	MenuCallbackHandler.alb_set_w_danger = on_number("w_danger")
	MenuCallbackHandler.alb_set_enable_relay = on_toggle("enable_relay")
	MenuCallbackHandler.alb_set_danger_avoidance = on_toggle("danger_avoidance")
	MenuCallbackHandler.alb_set_enable_profiler = on_toggle("enable_profiler")
	MenuCallbackHandler.alb_set_debug_overlay = on_toggle("debug_overlay")

	-- v3: predictive planner + logistics + tactical behaviours
	MenuCallbackHandler.alb_set_use_optimal_assignment = on_toggle("use_optimal_assignment")
	MenuCallbackHandler.alb_set_predictive_defer = on_toggle("predictive_defer")
	MenuCallbackHandler.alb_set_w_congestion = on_number("w_congestion")
	MenuCallbackHandler.alb_set_enable_staging = on_toggle("enable_staging")
	MenuCallbackHandler.alb_set_behavior_assist_combat = on_toggle("behavior_assist_combat")
	MenuCallbackHandler.alb_set_behavior_escort = on_toggle("behavior_escort")
	MenuCallbackHandler.alb_set_behavior_clear_path = on_toggle("behavior_clear_path")

	-- v5.7: external combat AI + survival
	MenuCallbackHandler.alb_set_external_combat_ai = on_toggle("external_combat_ai")
	MenuCallbackHandler.alb_set_combat_suspend_logistics = on_toggle("combat_suspend_logistics")
	MenuCallbackHandler.alb_set_combat_suspend_danger = on_number("combat_suspend_danger")
	MenuCallbackHandler.alb_set_combat_resume_delay = on_number("combat_resume_delay")
	MenuCallbackHandler.alb_set_combat_heartbeat_timeout = on_number("combat_heartbeat_timeout")
	MenuCallbackHandler.alb_set_interaction_danger_pause = on_toggle("interaction_danger_pause")
	MenuCallbackHandler.alb_set_legacy_combat_assist = on_toggle("legacy_combat_assist")

	-- v5.8: the Crew Combat Brain
	MenuCallbackHandler.alb_set_combat_brain_enabled = on_toggle("combat_brain_enabled")
	MenuCallbackHandler.alb_set_targeting_focus_fire = on_toggle("targeting_focus_fire")
	MenuCallbackHandler.alb_set_behavior_combat_position = on_toggle("behavior_combat_position")
	MenuCallbackHandler.alb_set_combat_brain_range = on_number("combat_brain_range")

	-- v4: threat assessment + combat assistance
	MenuCallbackHandler.alb_set_threat_enabled = on_toggle("threat_enabled")
	MenuCallbackHandler.alb_set_behavior_hold_cover = on_toggle("behavior_hold_cover")
	MenuCallbackHandler.alb_set_behavior_regroup = on_toggle("behavior_regroup")
	MenuCallbackHandler.alb_set_drill_management = on_toggle("drill_management")
	MenuCallbackHandler.alb_set_ecm_management = on_toggle("ecm_management")

	-- v3: preset buttons (apply a tuning bundle in one click)
	local function apply_preset(name)
		return function()
			if ALB.presets then ALB.presets.apply(name) end
		end
	end
	MenuCallbackHandler.alb_preset_balanced = apply_preset("balanced")
	MenuCallbackHandler.alb_preset_aggressive = apply_preset("aggressive")
	MenuCallbackHandler.alb_preset_cautious = apply_preset("cautious")
	MenuCallbackHandler.alb_preset_stealth = apply_preset("stealth")
	MenuCallbackHandler.alb_preset_performance = apply_preset("performance")

	-- v4.1: diagnostics settings
	MenuCallbackHandler.alb_set_log_subsystems = function(_, item)
		ALB:set_setting("log_subsystems", tostring(item:value() or ""))
	end
	MenuCallbackHandler.alb_set_log_to_file = on_toggle("log_to_file")
	MenuCallbackHandler.alb_set_log_json = on_toggle("log_json")
	MenuCallbackHandler.alb_set_log_color = on_toggle("log_color")
	MenuCallbackHandler.alb_set_log_ring = on_toggle("log_ring")
	MenuCallbackHandler.alb_set_log_ring_size = on_number("log_ring_size")
	MenuCallbackHandler.alb_set_log_file_max_kb = on_number("log_file_max_kb")
	MenuCallbackHandler.alb_set_log_file_keep = on_number("log_file_keep")
	MenuCallbackHandler.alb_set_log_watchdog = on_toggle("log_watchdog")
	MenuCallbackHandler.alb_set_log_metrics = on_toggle("log_metrics")

	-- v4.1: dump buttons. Each is guarded -- a diagnostic that crashes the menu
	-- would be a poor diagnostic. Console equivalents are AutoLootBots.dbg:<name>().
	local function dump(name)
		return function()
			if ALB.dbg and ALB.dbg[name] then
				pcall(function() ALB.dbg[name](ALB.dbg) end)
			end
		end
	end
	MenuCallbackHandler.alb_dump_all = dump("all")
	MenuCallbackHandler.alb_dump_jobs = dump("jobs")
	MenuCallbackHandler.alb_dump_reservations = dump("reservations")
	MenuCallbackHandler.alb_dump_scheduler = dump("scheduler")
	MenuCallbackHandler.alb_dump_bots = dump("bots")
	MenuCallbackHandler.alb_dump_mission = dump("mission")
	MenuCallbackHandler.alb_dump_nav = dump("nav")
	MenuCallbackHandler.alb_dump_perf = dump("perf")
	MenuCallbackHandler.alb_dump_watchdog = dump("watchdog")
	MenuCallbackHandler.alb_dump_tail = function()
		if ALB.dbg then pcall(function() ALB.dbg:tail(50) end) end
	end
	MenuCallbackHandler.alb_dump_help = dump("help")

	-- v3: action buttons
	MenuCallbackHandler.alb_reload_settings = function()
		if ALB.reload_settings then ALB:reload_settings() end
	end
	MenuCallbackHandler.alb_log_stats = function()
		if ALB.stats then
			ALB.logger:info(ALB.logger.SUB.cmd, nil, "%s", ALB.stats:report())
		end
	end
	MenuCallbackHandler.alb_self_test = function()
		if ALB.self_test then ALB:self_test() end
	end

	pcall(function()
		MenuHelper:LoadFromJsonFile(menu_file, ALB, ALB.settings)
	end)
end)
