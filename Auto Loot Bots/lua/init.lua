-- Auto Loot Bots :: bootstrap
--
-- Loaded (idempotently) from both hook entry points -- boot.lua (gamesetup)
-- and menu.lua (menumanager) -- so the mod is fully initialised whichever runs
-- first. Creates the global namespace, loads every module in dependency order,
-- then loads persisted settings. Guarded so it only ever runs once.

if _G.AutoLootBots and _G.AutoLootBots._loaded then
	return
end

_G.AutoLootBots = _G.AutoLootBots or {}
local ALB = _G.AutoLootBots

ALB.VERSION = "5.8.0-dev"
-- Capture the mod's folder from whichever hook loaded us first.
ALB.mod_path = ALB.mod_path or ModPath

-- v4.1: boot is timed and counted. A module that fails to load is already fatal
-- and reported; what was missing was knowing which modules loaded at all and how
-- long the whole thing took -- the first question when the mod appears absent.
local boot_loaded, boot_failed, boot_seconds = 0, 0, 0

local function load_module(rel)
	local t0 = (os and os.clock) and os.clock() or 0
	local ok, err = pcall(dofile, ALB.mod_path .. "lua/" .. rel)
	local dt = ((os and os.clock) and os.clock() or 0) - t0
	boot_seconds = boot_seconds + dt
	if ok then
		boot_loaded = boot_loaded + 1
		-- The logger exists from the second module onward; earlier calls are simply
		-- dropped, which is correct -- there is nowhere to put them yet.
		local L = ALB.logger
		if L and L.trace then
			L:trace(L.SUB.boot, nil, "loaded %s (%.1fms)", rel, dt * 1000)
		end
	else
		boot_failed = boot_failed + 1
		log("[Auto Loot Bots] FATAL: could not load " .. tostring(rel) .. ": " .. tostring(err))
	end
end

-- Order matters where a module captures another at load time (deposit/scheduler
-- take a local ALB.assignment, defined in jobs). Everything else is referenced
-- at call time, so this straight top-to-bottom load is safe.
-- v4.1 diagnostics: the structured logging core must exist before anything else,
-- since every later module reports through it (and log.lua is now its facade).
load_module("logging/core.lua")   -- levels, subsystems, gate, record dispatch
load_module("log.lua")            -- leveled logger (compatibility facade)
load_module("logging/format.lua") -- text + JSON Lines record formatters
load_module("logging/sinks.lua")  -- console, flight recorder, rotating file, JSON
load_module("logging/context.lua") -- ambient context: frame, tick, mission state
-- v3 core framework: event bus + manager registry, loaded early so every later
-- module (and config's hot-reload) can reference them. All pure Lua.
load_module("core/events.lua")  -- publish/subscribe event bus
load_module("core/manager.lua") -- manager lifecycle base
load_module("core/registry.lua")-- ordered manager registry
-- v4 core spine: shared blackboard, capability probes, host-only sync wrapper, and
-- the generalised task-type registry. All pure Lua, loaded early so config's
-- hot-reload and every later module (and the mission coordinator) can build on
-- them. Additive: with no task types registered they leave the v3 flow unchanged.
load_module("core/blackboard.lua")   -- shared coordination store (claims + facts)
load_module("core/suspension.lua")   -- v5.7 logistics suspension tokens + resume points
load_module("core/capabilities.lua") -- runtime capability feature-detection
load_module("core/rng.lua")          -- v5 seeded random source (see controller:_activate)
load_module("net/sync.lua")          -- host-only synced-broadcast wrapper
load_module("tasks/task.lua")        -- generalised task-type registry
load_module("interaction/fsm.lua")   -- v5 deterministic interaction state machine (pure)
load_module("config.lua")       -- settings + tuning constants
load_module("config/presets.lua") -- one-click behaviour presets
load_module("sensors.lua")      -- util, bags, bots (read-only sensing)
-- v4.1: the instrumentation taps wrap the event bus, the manager registry, the
-- task registry and util.try, so they load once all four exist. Self-detaching:
-- with logging off they leave every one of those functions untouched.
load_module("logging/tap.lua")  -- automatic instrumentation of the four chokepoints
load_module("nav.lua")          -- nav lookups, route/nav cache, danger
load_module("nav/placement.lua")-- v5.7 destination spacing + the navmesh snap rule
load_module("destinations.lua") -- dynamic drop-off discovery
load_module("jobs.lua")         -- assignment index + pickup/deliver/deposit state machine
load_module("deposit.lua")      -- securing at the drop-off
load_module("scheduler.lua")    -- scoring + global assignment
load_module("relay.lua")        -- opt-in bot-to-bot chaining
load_module("priorities.lua")   -- suspend/resume (revive priority)
load_module("diagnostics.lua")  -- profiler + debug overlay
load_module("core/hooks.lua")   -- vanilla event hooks (installed on heist start)
load_module("controller.lua")   -- the throttled orchestrator

-- v3 managers -- each self-registers into ALB.registry and is driven by the
-- controller/registry. Loaded after the primitives they build on.
load_module("planning/assignment_solver.lua")-- Hungarian optimal assignment
load_module("planning/cost_model.lua")        -- (bot,bag) cost incl. congestion
load_module("planning/predictor.lua")         -- ETA lookahead for redistribution
load_module("managers/mission_analysis.lua") -- escape state, transports, transitions
-- v5.7: the danger authority loads BEFORE the maps it reads. It is a plain library
-- that answers live, so nothing here depends on tick order -- but every later
-- module, threat included, resolves "how dangerous is this" through it, and a
-- definition has to exist before the modules that call it are read.
load_module("intel/danger.lua")              -- v5.7 the one definition of "dangerous"
load_module("managers/threat.lua")           -- v4 danger map (shared threat sensing)
-- v5 perception. Registration order IS tick order, so the world model must sit
-- after the managers it reads (mission analysis, threat) and before the ones that
-- read it (coordinator, behaviour). Moving this line moves that guarantee.
load_module("perception/world_model.lua")    -- v5 fused per-scan mission snapshot
load_module("intel/influence.lua")           -- v5 temporal + predictive danger field
load_module("intel/visibility.lua")           -- v5 budgeted line-of-sight sampling
load_module("intel/intent.lua")               -- v5 per-player goal inference
-- v5.7 the combat-provider architecture. Auto Loot Bots owns none of the decisions
-- these modules route: they exist to hand them to whoever is best placed to make
-- them, and to take them back safely when that mod stops answering.
--
-- The registry ticks HERE, after the sensing it reads and before every consumer of
-- capability ownership -- the mission planner, the behaviour manager and the bridge
-- all need this scan's answer to "who owns retreat", not the previous scan's.
load_module("providers/contract.lua")         -- v5.7 capability vocabulary + validation
load_module("providers/lifecycle.lua")        -- v5.7 provider state machine (pure)
load_module("providers/health.lua")           -- v5.7 heartbeat, strikes, violations
load_module("providers/detect_db.lua")        -- v5.7 known AI mods (data only)
load_module("providers/detect.lua")           -- v5.7 registration / probe / database
load_module("providers/registry.lua")         -- v5.7 registration + capability ownership
load_module("planning/bt.lua")                -- v5 behaviour-tree primitives (pure)
load_module("planning/htn.lua")               -- v5 hierarchical task decomposition (pure)
load_module("planning/mission_plan.lua")      -- v5 mission decomposition (proposes only)
-- v5 arbitration sits above both schedulers. It must tick AFTER the planner it
-- reads and BEFORE the coordinator that consumes its budget; the loot scheduler
-- runs in an earlier controller phase and so reads the previous scan's budget.
load_module("planning/arbiter.lua")           -- v5 goal arbitration (off by default)
load_module("managers/teamwork.lua")          -- v5 roles, overload, orphaned-claim reaping
-- The bridge ticks after ownership is settled and BEFORE the schedulers it gates:
-- a bot it suspends this scan must already be out of the loot pool by the time the
-- task scheduler looks for candidates, or the crew is divided twice.
load_module("providers/bridge.lua")           -- v5.7 suspend -> delegate -> resume
load_module("human/persona.lua")              -- v5 per-bot timing/variation, from the heist seed
load_module("human/gate.lua")                 -- v5 decision gate (off by default)
load_module("managers/navigation.lua")       -- stuck detection, recovery, routing helpers
load_module("managers/reservation.lua")       -- reservation facade + congestion
load_module("managers/task_scheduler.lua")    -- predictive, globally-optimal planner
load_module("managers/coordinator.lua")       -- v4 mission coordinator (inert until task types register)
-- The driver must load before the definitions that register into it.
load_module("managers/interaction.lua")       -- v5 interaction driver (inert until a definition registers)
load_module("managers/drills.lua")            -- drill repair (interaction definition, opt-in)
load_module("managers/ecm.lua")               -- ECM chaining (in-place interaction, experimental, opt-in)
-- v5.8 the Crew Combat Brain's election half. Registration order is tick
-- order, so the brain must tick BEFORE the behaviour manager: the positioning
-- behaviour reads the focus during the behaviour tick, and a brain that ticked
-- after it would feed every firing-position election a scan-stale focus. It
-- still sits after the provider registry, whose serves() answer gates every
-- election, and after the threat/danger intel it reads.
load_module("combat_ai/targeting.lua")        -- v5.8 threat scoring + focus fire
load_module("combat_ai/brain.lua")            -- v5.8 focus election + gates
load_module("managers/behavior.lua")          -- utility-AI role selector
load_module("behaviors/core.lua")             -- carry_loot / revive / wait (passive)
load_module("behaviors/tactical.lua")         -- clear_path (logistics support, opt-in)
-- v5.7 survival: category-2 only. Nothing under this directory selects a target,
-- evaluates a firing position or decides to engage; a boundary test enforces that.
load_module("survival/safety.lua")            -- v5.7 retreat / crew centre / isolation
load_module("survival/behaviors.lua")         -- v5.7 hold_cover / regroup (danger-aware)
-- v5.8 the Crew Combat Brain's positioning half: loaded after the behaviour
-- manager and survival because its descriptor joins their contest -- unlike
-- the brain above, it registers a behaviour rather than a manager, so this
-- line's position sets contest membership, not tick order. An external
-- provider that registers takes what it claims.
load_module("combat_ai/positioning.lua")      -- v5.8 firing-position behaviour
-- Loaded after the behaviour manager, because it registers descriptors into it.
load_module("providers/deprecated.lua")       -- v5.7 DEPRECATED assist / escort
load_module("combat.lua")                      -- v5.7 DEPRECATED shim for ALB.combat
load_module("ecm.lua")                         -- v4 ECM coverage/chaining core (pure)
load_module("logistics/staging.lua")          -- forward staging-point planner
load_module("logistics/redistribution.lua")   -- switch-to-better-drop-off planner
load_module("managers/delivery.lua")          -- moving target, redistribution, staging
load_module("managers/stats.lua")             -- session logistics statistics
load_module("logging/metrics.lua")             -- counters, timings, cache ratios
load_module("logging/invariants.lua")          -- shared state invariants
load_module("managers/recovery.lua")          -- v5 autonomous repair of stale claims + indexes
-- v5.7: the public surface. Loaded late because it reads every subsystem above it,
-- and it is the ONLY thing an external combat AI is supported in touching.
load_module("api/state.lua")                  -- v5.7 read-only state export
load_module("api/control.lua")                -- v5.7 interruption requests
load_module("logging/watchdog.lua")           -- derived warnings (registers as a manager)
load_module("logging/commands.lua")            -- ALB.dbg.* runtime dump commands
load_module("selftest.lua")                   -- in-game invariant self-test

ALB:load_settings()

ALB._loaded = true
ALB.logger:info(ALB.logger.SUB.boot, nil,
	"loaded v%s (host-authoritative) -- %d modules in %.0fms%s",
	ALB.VERSION, boot_loaded, boot_seconds * 1000,
	boot_failed > 0 and string.format(", %d FAILED", boot_failed) or "")
