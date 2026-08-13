-- Auto Loot Bots :: configuration
--
-- Holds the user-facing settings (exposed through the BLT options menu) and a
-- small block of internal tuning constants. Settings persist to a flat file in
-- the SuperBLT SavePath so choices survive between sessions. The mod is fully
-- functional on defaults alone, so a missing/failed settings file is harmless.

local ALB = _G.AutoLootBots
-- v4.1: the structured logger. Bound once here so every probe below is a
-- statement with no return value anyone reads -- instrumentation must never
-- be able to influence control flow.
local L = ALB.logger

-- Internal tuning constants. Kept out of the menu to avoid overwhelming users;
-- every value has a safe default derived from vanilla behaviour.
ALB.C = {
	pickup_pause = 0.5,             -- seconds the bot settles at the bag before linking it
	deposit_verify_delay = 1.25,    -- grace before the deterministic secure fallback fires
	pickup_interrupt_dis = 700,     -- bot won't path into threats closer than this while fetching
	carry_interrupt_health = 0.5,   -- bot bails out of a carry when hurt below this ratio
	max_assign_per_tick = 2,        -- new pickups started per scan (spreads work, avoids spikes)
	max_deposit_attempts = 3,       -- give up on a bag that keeps failing to secure (anti-loop)
	max_deliver_retries = 12,       -- give up delivering a bag whose drop-off can't be pathed to
	special_carry_type = "being",   -- carry type used by body bags / hostages (excluded by default)

	-- v2: navigation & route cache -------------------------------------------
	nav_cache_ttl = 1.0,            -- seconds a cached position->nav lookup stays valid
	nav_cache_grid = 100,           -- position rounding (cm) for nav-cache keys
	route_cache_ttl = 2.0,          -- seconds a cached coarse route stays valid
	max_route_scores_per_tick = 24, -- cap synchronous coarse searches per scan (perf)
	segment_len_estimate = 600,     -- fallback length (cm) per coarse segment when no positions

	-- v2: relay / chaining ---------------------------------------------------
	relay_min_route_len = 4000,     -- only consider a relay for routes longer than this (cm)
	relay_benefit_margin = 0.65,    -- relay must cut remaining route to <= this fraction of direct
	relay_catch_gap = 250,          -- receiver must be within this of the handoff point (cm)

	-- v2: diagnostics --------------------------------------------------------
	profiler_window = 60,           -- samples kept in each phase moving-average
	profiler_report_interval = 15,  -- seconds between profiler log lines

	-- v3: mission analysis ---------------------------------------------------
	mission_static_ttl = 2.0,       -- max seconds a static (no moving transport)
	                                -- destination set is trusted before a forced
	                                -- re-enumeration, even if no event fired

	-- v3: predictive planner -------------------------------------------------
	solver_max_cells = 400,         -- bots*bags above this fall back to greedy (perf)
	bot_speed_estimate = 400,       -- assumed run speed (units/s) for ETA estimates
	max_defer_per_tick = 1,         -- cap predictive deferrals per scan (anti-starve)
	defer_horizon = 3.0,            -- a busy bot freeing within this may claim a haul
	defer_long_route = 8000,        -- only defer assignments whose route is this long

	-- v3: navigation manager -------------------------------------------------
	stuck_sample_move = 60,         -- min world-units a moving bot should cover per
	                                -- scan; below this (while still far from target)
	                                -- counts toward being stuck
	stuck_time = 1.5,               -- seconds of no progress before recovery fires
	stuck_recover_cooldown = 3.0,   -- min seconds between recovery re-issues per bot
	stuck_arrive_radius = 200,      -- within this of the target the bot is "arriving",
	                                -- not en route, so no stuck check applies
	moving_target_refresh = 300,    -- a drop-off that moved this far since the deliver
	                                -- objective was issued warrants a refresh (Phase 5)

	-- v3: behaviour manager (utility AI) -------------------------------------
	behavior_hysteresis = 1.25,     -- current behaviour's score bonus (anti-thrash)
	behavior_reposition_duration = 2.0, -- seconds a reposition objective holds
	behavior_assist_range = 3000,   -- max distance to move to support an ally (Loud)
	behavior_escort_range = 2500,   -- max distance to guard a player
	behavior_stuck_recent = 4.0,    -- how recently a stuck bot counts for clear_path

	-- v4: combat-assistance behaviours (threat-aware, idle bots only) -----------
	behavior_cover_danger = 1.5,    -- point-danger above which an idle bot seeks cover
	behavior_cover_range = 3000,    -- max distance to a candidate cover position (cm)
	behavior_regroup_isolated = 2500, -- farther than this from the crew = "isolated"
	behavior_regroup_range = 8000,  -- distance over which regroup urgency scales to full
	behavior_cover_spread = 300,    -- ring radius bots are distributed around a shared
	                                -- destination, so they gather near it, not onto it
	behavior_cover_gap = 300,       -- minimum spacing between two bots' destinations
	                                -- in one scan; below this they overlap and the
	                                -- forward bot's hitbox blocks the rear one's fire
	behavior_reposition_arrive = 300, -- within this of the destination, do not re-order
	behavior_reissue_hold = 4.0,    -- seconds an unchanged order is left alone
	behavior_reissue_move = 400,    -- destination drift under this does not re-order

	-- v3: cooperative logistics (delivery manager) ---------------------------
	redistribute_margin = 0.8,      -- switch drop-off only if this much shorter
	stage_min_route = 8000,         -- only stage (relay via ground drop) long hauls
	stage_frac = 0.6,               -- how far along the route to place the staging point
	stage_progress_min = 0.2,       -- min forward progress a staging hop must make
	max_stage_hops = 3,             -- cap staging hops per bag (guarantees progress)

	-- v4: threat assessment --------------------------------------------------
	threat_interval = 0.5,          -- min seconds between danger-map rebuilds (throttle)
	threat_radius = 2000,           -- enemy danger influence radius (cm); falls off to 0
	threat_default_weight = 1,      -- danger weight of an ordinary enemy
	-- danger weight per special enemy tweak-table id (heavier = more dangerous)
	threat_special_weights = {
		tank = 5, spooc = 4, taser = 4, sniper = 4, shield = 2, medic = 2,
		phalanx_minion = 2, phalanx_vip = 3,
	},
	threat_intensity = { low = 2, medium = 8, high = 16 }, -- weighted-count -> level
	threat_danger = { low = 0.5, medium = 1.5, high = 3.0 }, -- point danger -> level

	-- v5: influence map (temporal + predictive danger) ------------------------
	influence_interval = 0.5,       -- min seconds between map rebuilds (throttle)
	influence_cell = 500,           -- spatial-hash bucket size (cm)
	influence_radius = 2000,        -- sampling falloff radius; matches threat_radius
	                                -- so the two layers read on the same scale
	influence_alpha = 0.35,         -- smoothing toward a newly observed value
	influence_half_life = 4.0,      -- seconds for unobserved danger to halve
	influence_epsilon = 0.05,       -- faded cells below this are dropped
	influence_max_cells = 256,      -- hard bound on field size (cost + memory)
	influence_horizon = 1.0,        -- seconds of lead used by the predicted layer

	-- v5: budgeted line of sight ---------------------------------------------
	los_budget = 8,                 -- real raycasts allowed per scan (hard cap)
	los_cache_ttl = 1.0,            -- seconds an answer stays fresh (doors move)
	los_cache_grid = 100,           -- endpoint rounding (cm) for cache keys
	los_cache_max = 256,            -- bounded cache; evicted wholesale when full

	-- v5: intent prediction ---------------------------------------------------
	intent_combat_danger = 1.5,     -- danger at a player's position that reads as
	                                -- "fighting"; matches threat_danger.medium
	intent_advance_speed = 150,     -- units/s above which a player is travelling
	intent_revive_range = 2500,     -- max distance to be presumed the reviver
	intent_confident = 0.9,         -- confidence for a directly observed state
	intent_inferred = 0.6,          -- confidence for an inferred one

	-- v5: goal arbitration weights ------------------------------------------
	-- task_base sits above loot_base on purpose: a jammed drill halts the heist
	-- while a bag is incremental, so one blocked objective outbids a couple of
	-- loose bags -- but a floor covered in loot still wins most of the crew.
	arb_loot_base = 10,             -- value of there being any loot work at all
	arb_loot_per_bag = 2,           -- added per loose bag...
	arb_loot_bag_cap = 5,           -- ...up to this many (40 bags is not 4x 10)
	arb_loot_escape_bonus = 8,      -- an open escape makes securing urgent
	arb_loot_staging_factor = 0.5,  -- no drop-off yet: staging is worth less
	arb_loot_danger_factor = 0.6,   -- hauling through a firefight loses bags
	arb_task_base = 14,             -- value of there being any blocked objective
	arb_task_per_item = 6,          -- added per pending task candidate

	-- v5: teamwork -----------------------------------------------------------
	team_overload_claims = 3,       -- a bot holding more claims than this is flagged
	team_orphan_confirm = 2,        -- consecutive scans an orphaned claim must be
	                                -- seen before it is released (a bot missing from
	                                -- one roster read is not a dead bot)

	-- v5: humanisation ranges (drawn per bot, then scaled by human_intensity) --
	human_reaction_min = 0.15,      -- seconds before a decision is acted on
	human_reaction_max = 0.6,
	human_period_min = 0.4,         -- seconds between tactical re-evaluations
	human_period_max = 1.2,
	human_jitter_max = 150,         -- destination offset radius (cm)
	human_hesitation_max = 0.15,    -- utility margin that reads as "too close to call"
	human_confirm_max = 0.25,       -- chance of a double-take before committing

	-- v5: interaction driver -------------------------------------------------
	interaction_range = 200,        -- how close counts as "at the target"
	interaction_cooldown = 5,       -- seconds a failed target is left alone

	-- v5: autonomous recovery ------------------------------------------------
	recovery_interval = 5,          -- seconds between repair sweeps
	recovery_stale_ttl = 45,        -- no progress for this long = abandoned. Well
	                                -- above the FSM's own cumulative reach budget,
	                                -- so a working instance always ends first
	recovery_max_per_sweep = 2,     -- releases per sweep; handing back a dozen
	                                -- targets at once would cause a stampede

	-- v5.7: combat provider lifecycle ----------------------------------------
	provider_strikes = 3,           -- consecutive throwing callbacks before a
	                                -- provider is failed and the built-in one
	                                -- takes its capabilities back
	provider_probation_beats = 3,   -- clean heartbeats a recovered provider must
	                                -- serve before it may own anything again. A
	                                -- provider failing intermittently would
	                                -- otherwise flip bots between two brains
	provider_heartbeat_timeout = 6, -- fallback when the user-facing setting is
	                                -- absent (headless tests, early boot)
	combat_hold_max = 30,           -- a provider still heartbeating but sitting on
	                                -- the same bot longer than this has broken the
	                                -- contract; the hold is released and it fails
	combat_resume_danger = 1.2,     -- danger must fall BELOW this to resume, while
	                                -- suspension triggers at combat_suspend_danger.
	                                -- The gap is the hysteresis: one threshold
	                                -- would have bots start and stop on the edge

	-- v4: task lifecycle -----------------------------------------------------
	task_timeout = 30,              -- seconds before a stuck task instance is abandoned

	-- v4: drill management ---------------------------------------------------
	drill_timeout = 20,             -- seconds before a drill-repair task is abandoned
	drill_scan_interval = 5,        -- seconds between fallback sweeps for drills the
	                                -- TimerGui:update hook never saw

	-- v4: ECM management (experimental) --------------------------------------
	ecm_max_active = 2,             -- never keep more than this many jammers up at once
	ecm_renew_lead = 5,             -- place the next ECM this long before coverage lapses
	ecm_duration = 20,              -- assumed jammer lifetime (s) for chain scheduling

	-- v5.8: Crew Combat Brain tuning
	combat_focus_hysteresis = 1.3,      -- margin a rival must beat to steal focus
	combat_position_ring = 800,         -- candidate firing-position radius (cm)
	combat_position_danger_limit = 2.0, -- never elect a spot hotter than this
	combat_position_utility = 35,       -- cap: below hold_cover (45), above regroup (25)
	combat_position_probes = 3,         -- sightline raycasts per election (los_budget guard)
}

-- User-facing defaults. Keys here define the full, valid settings surface;
-- anything not present in DEFAULTS is ignored on load and rejected on set.
ALB.DEFAULTS = {
	enabled = true,
	stealth_enabled = true,         -- headline ability: carry during stealth
	loud_enabled = true,
	scan_interval = 0.4,            -- seconds between heavy scans (performance throttle)
	max_looters = 0,                -- 0 = all available bots may loot; N = cap concurrent looters
	respect_ai_carry = false,       -- false = carry every securable bag type
	exclude_special_bags = true,    -- skip body bags / hostages
	revive_priority = true,         -- free looters yield to revive downed allies
	revive_range = 2500,            -- max distance a bot will divert to revive (game units)
	persistent_carry = false,       -- true = never abandon a carry (ignore combat while delivering)
	min_bag_value = 0,              -- ignore bags cheaper than this

	-- v2: scheduler scoring weights (0 disables a factor; defaults reproduce
	-- roughly v1's nearest-first behaviour while adding value/mission bias).
	w_value = 0.6,                  -- prefer more valuable bags
	w_efficiency = 0.6,             -- prefer value per unit of route length
	w_distance = 1.0,              -- prefer shorter routes (bot->bag->drop-off)
	w_mission = 1.5,                -- prefer mandatory bags while the objective needs them
	w_escape = 0.8,                 -- prefer bags once an escape/secure point is open
	w_danger = 1.0,                 -- (Loud) avoid routes through unsafe areas

	-- v4: threat assessment (read-only sensing; on by default -- assist-tuned)
	threat_enabled = true,          -- build a live danger map for the module layer

	-- v5.7: external combat AI ------------------------------------------------
	-- Auto Loot Bots does not make combat decisions. When a compatible combat-AI
	-- mod registers, it takes over the capabilities it declares and this mod keeps
	-- doing logistics. With nothing registered every one of these is inert, and the
	-- mod behaves exactly as 5.6 did.
	external_combat_ai = true,      -- let a registered combat-AI mod own combat
	combat_suspend_logistics = true,-- pause a bot's loot work while a combat AI
	                                -- handles danger for it. No effect at all
	                                -- unless a provider is actually registered
	combat_suspend_danger = 2.5,    -- point danger at which logistics pause
	combat_resume_delay = 2.0,      -- seconds of calm before unfinished work resumes
	combat_heartbeat_timeout = 6.0, -- seconds of provider silence before Auto Loot
	                                -- Bots takes its bots back. Nothing is stranded:
	                                -- bags stay carried, reservations stay held
	interaction_danger_pause = true,-- do not START a drill or ECM interaction while
	                                -- standing somewhere dangerous
	legacy_combat_assist = true,    -- DEPRECATED category gate for the pre-5.7
	                                -- assist-combat and escort behaviours. ON so
	                                -- that upgrading changes nothing for a player
	                                -- who had one of them switched on; both are
	                                -- still off by default individually. This is
	                                -- the switch that flips to off in a later
	                                -- version, ahead of removal. See
	                                -- docs/MIGRATION-v5.7.md

	-- v5.8: the Crew Combat Brain --------------------------------------------
	-- First-party combat tactics, served as the built-in default provider. An
	-- external combat-AI mod that registers still takes whatever it claims.
	combat_brain_enabled = true,     -- master switch for the built-in combat brain
	targeting_focus_fire = true,     -- crew concentrates fire on one elected target
	behavior_combat_position = true, -- bots take firing positions during a fight
	combat_brain_range = 3000,       -- focus/positioning engagement range (cm)

	-- v5: perception. The world model only READS the mission and publishes one
	-- fused snapshot, so it changes no behaviour on its own and is on by default.
	-- Switching it off makes every v5 consumer fall back to its v4 sensing path.
	world_model = true,
	-- v5: situational awareness. Both READ the world; neither issues an objective,
	-- so both are on by default. The influence map adds memory and prediction to
	-- the danger picture; intent prediction infers what each player is trying to do.
	influence_map = true,
	intent_prediction = true,
	-- Line-of-sight sampling is budgeted, not a visibility model: a handful of real
	-- raycasts per scan, cached, answering only what the planner asks. See
	-- intel/visibility.lua for why it reports "unknown" rather than guessing.
	los_sampling = true,
	-- The mission planner decomposes the heist into ordered steps and publishes
	-- them. It issues nothing -- acting on a plan is the arbitration layer's job --
	-- so it is read-only and on by default.
	mission_planning = true,
	-- v5: goal arbitration divides the crew between loot and pending mission tasks
	-- before either scheduler runs. OFF by default: it is the one v5 layer that
	-- changes how the proven loot flow gets its bots, so it stays opt-in until
	-- validated in a real heist. With it off the mod behaves exactly as 4.1.0 did.
	goal_arbitration = false,
	-- v5: teamwork publishes each bot's role and flags overloaded bots (read-only),
	-- and releases resources still claimed by a bot that has left the crew. That
	-- reaping is purely corrective -- it frees work nobody can do -- so it is on.
	team_coordination = true,
	-- v5: the interaction driver runs mission-object work as an explicit state
	-- machine with per-phase timeouts, immediate failover and guaranteed cleanup.
	-- On by default, but INERT until a definition registers -- and every definition
	-- carries its own opt-in setting, so this alone changes nothing.
	interaction_fsm = true,
	-- v5: autonomous recovery releases reservations nobody is progressing and
	-- repairs the blackboard's claim indexes. Purely corrective -- it frees work
	-- nobody can do and never cancels, re-issues or moves anything -- so it is on.
	autonomous_recovery = true,
	-- v5: humanisation. Reaction delays, staggered re-evaluation, movement
	-- variation and hesitation on close calls. OFF until validated in a real
	-- heist: it deliberately makes bots slower than optimal. `human_intensity`
	-- scales everything, and at 0 the behaviour is identical to 4.1.0.
	human_behavior = false,
	human_intensity = 60,           -- 0-100
	-- v4: drill management -- OFF by default until validated in-game (a new bot
	-- capability that mutates game state); bots walk to a jammed drill and restart it.
	drill_management = false,
	-- v4: ECM management (experimental) -- OFF by default; bots place/chain ECM
	-- jammers to hold stealth coverage. Deployable spawn + peer ownership is the
	-- riskiest game surface, so it stays opt-in until validated in-game.
	ecm_management = false,

	-- v3: predictive planner tuning
	use_optimal_assignment = true,  -- globally optimal (Hungarian) vs v2 greedy
	w_congestion = 0.5,             -- discourage piling bots onto one drop-off
	predictive_defer = true,        -- hold a long haul when a bot frees up nearer it

	-- v2: behaviour toggles
	-- v3: tactical behaviours (off by default -- safe, vanilla-neutral defaults)
	behavior_assist_combat = false, -- idle bots move to support allies in hot zones
	behavior_escort = false,        -- idle bots guard the nearest/most-exposed player
	behavior_clear_path = false,    -- idle bots help unstick a wedged teammate
	-- v4 combat assistance -- on by default (assist-tuned); only act on idle bots
	-- under elevated threat, only issue gentle repositions, never override combat.
	behavior_hold_cover = true,     -- idle bots in a hot spot relocate to safer cover
	behavior_regroup = true,        -- isolated idle bots consolidate with the crew under fire

	enable_staging = false,         -- opt-in: break long hauls into forward hops
	enable_relay = false,           -- opt-in bot-to-bot chaining on long routes
	danger_avoidance = true,        -- bias against unsafe areas while Loud
	enable_profiler = false,        -- log per-phase timing
	debug_overlay = false,          -- draw bot -> target lines in-world (host screen)

	log_level = 3,                  -- INFO. 0=OFF 1=ERROR 2=WARN 3=INFO 4=DEBUG 5=TRACE.
	                                -- These numbers are frozen (see logging/core.lua):
	                                -- players have this value persisted from earlier
	                                -- versions, so TRACE was added above DEBUG.

	-- v4.1: structured diagnostics ------------------------------------------
	-- Defaults are deliberately console-only: a normal install opens no files and
	-- runs no derived analysis, so the layer costs a gate lookup per call site.
	log_subsystems = "",            -- "" = every subsystem; else "nav,jobs,scheduler"
	log_to_file = false,            -- mirror the log to a rotating file in SavePath
	log_json = false,               -- also write JSON Lines, for automated analysis
	log_color = false,              -- ANSI colour (only useful on a terminal sink --
	                                -- the SuperBLT log is a file, so this is opt-in)
	log_ring = true,                -- in-memory flight recorder (no I/O); what the
	                                -- debug commands dump when a player reports a bug
	log_ring_size = 512,            -- records retained by the flight recorder
	log_file_max_kb = 512,          -- rotate the file sink past this size
	log_file_keep = 3,              -- rotated generations kept on disk
	log_watchdog = true,            -- derive warnings (stuck bots, duplicate
	                                -- reservations, deadlocks, performance spikes)
	log_metrics = false,            -- timing histograms + memory snapshots (costs
	                                -- work every scan, so opt-in)
}

-- Live settings table, seeded from defaults.
ALB.settings = ALB.settings or {}
for k, v in pairs(ALB.DEFAULTS) do
	if ALB.settings[k] == nil then ALB.settings[k] = v end
end

-- v4.1: the logger loaded before settings existed, so it is running on its
-- built-in default level. Rebuild its gate now that the real surface is seeded,
-- and again whenever a setting changes (subscribed below, once the event bus is
-- guaranteed present). Guarded so config stays loadable on its own in tests.
if ALB.logger and ALB.logger.configure then ALB.logger:configure() end

local function settings_path()
	return (SavePath or "") .. "auto_loot_bots.txt"
end

-- Flat scalar serializer -- settings are only booleans and numbers.
local function serialize(t)
	local parts = {}
	for k, v in pairs(t) do
		local tv = type(v)
		local vs
		if tv == "boolean" or tv == "number" then
			vs = tostring(v)
		else
			vs = string.format("%q", tostring(v))
		end
		parts[#parts + 1] = string.format("[%q]=%s", k, vs)
	end
	return "return {" .. table.concat(parts, ",") .. "}"
end

function ALB:save_settings()
	local ok, err = pcall(function()
		local f = io.open(settings_path(), "w")
		if not f then return end
		f:write(serialize(self.settings))
		f:close()
	end)
	if not ok then L:warn(L.SUB.config, nil, "could not save settings: %s", tostring(err)) end
end

-- v4.1: rebuild the logger's precomputed gate after any change to the settings
-- that feed it. Called directly from the three mutation points rather than only
-- via the settings_changed event, so the gate is correct even during early boot
-- when the event bus may not be wired up yet.
local function reconfigure_logger()
	if ALB.logger and ALB.logger.configure then ALB.logger:configure() end
	if ALB.log_sinks and ALB.log_sinks.reconfigure then ALB.log_sinks:reconfigure() end
	if ALB.log_tap and ALB.log_tap.reconfigure then ALB.log_tap:reconfigure() end
	if ALB.watchdog and ALB.watchdog.reconfigure then ALB.watchdog:reconfigure() end
	if ALB.log_metrics and ALB.log_metrics.reconfigure then ALB.log_metrics:reconfigure() end
end

function ALB:load_settings()
	local ok, err = pcall(function()
		local f = io.open(settings_path(), "r")
		if not f then return end
		local content = f:read("*a")
		f:close()
		if not content or content == "" then return end
		local chunk = loadstring(content)
		if not chunk then return end
		local ok2, data = pcall(chunk)
		if ok2 and type(data) == "table" then
			-- Only accept known keys, preserving type-correct values.
			for k, _ in pairs(self.DEFAULTS) do
				if data[k] ~= nil then self.settings[k] = data[k] end
			end
		end
	end)
	if not ok then L:warn(L.SUB.config, nil, "could not load settings: %s", tostring(err)) end
	reconfigure_logger()
end

function ALB:set_setting(key, value)
	if self.DEFAULTS[key] == nil then return end
	self.settings[key] = value
	self:save_settings()
	reconfigure_logger()
	L:debug(L.SUB.config, nil, "set %s = %s", tostring(key), tostring(value))
	-- v3: announce the change so managers can re-cache derived values live
	-- (runtime hot-reload). Guarded: the event bus may not be loaded yet during
	-- early boot, and settings are always read live regardless.
	if self.events and self.events.emit then
		self.events:emit("settings_changed", { key = key, value = value })
	end
end

-- v3: re-read settings from disk at runtime and announce the change, so edits
-- made to the save file (or a restored backup) apply without restarting the
-- game. Returns true if the file was read. Settings are read live every scan, so
-- most take effect on the next tick; managers that cache derived values listen
-- for "settings_changed" to recompute.
function ALB:reload_settings()
	self:load_settings()
	if self.events and self.events.emit then
		self.events:emit("settings_changed", { key = nil, value = nil, reloaded = true })
	end
	L:info(L.SUB.config, nil, "settings reloaded from disk")
	return true
end

-- Gates the controller on stealth/loud. Stealth is "still possible" while the
-- group AI reports whisper mode; once the alarm goes off we treat it as loud.
-- v4.1: "the mod isn't doing anything" is the most common report, and the cause is
-- nearly always one of the gates below. Naming the specific gate turns a support
-- thread into a one-line answer.
--
-- This runs every frame, so the reason is remembered and only logged when it
-- CHANGES -- otherwise a switched-off mod would write a line per frame forever.
-- A running mod logs nothing at all.
local last_gate_reason = nil

local function gate(reason)
	if reason ~= last_gate_reason then
		last_gate_reason = reason
		if reason then
			L:debug(L.SUB.controller, nil, "not running: %s", reason)
		end
	end
	return reason == nil
end

function ALB:is_enabled_for_mode()
	if not self.settings.enabled then return gate("the mod is disabled in the options") end
	local gstate = managers.groupai and managers.groupai:state()
	if not gstate then return gate("no group-AI state (not in a heist yet)") end
	local stealth = false
	if gstate.whisper_mode then
		stealth = gstate:whisper_mode() and true or false
	end
	if stealth then
		if self.settings.stealth_enabled then return gate(nil) end
		return gate("this is a stealth heist and stealth support is off")
	end
	if self.settings.loud_enabled then return gate(nil) end
	return gate("this heist has gone loud and loud support is off")
end
