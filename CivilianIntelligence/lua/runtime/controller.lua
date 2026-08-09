-- Civilian Intelligence :: orchestration
--
-- Ties perception to the cognitive model. Every hook body in runtime/hooks.lua is a
-- one-line call into this module, so the logic is testable without a hook system and
-- the hook file stays a plain wiring list.
--
-- THERE IS NO TICK. Nothing here is scheduled. Every entry point is a vanilla event
-- the game was going to raise anyway -- an alert delivered, a detection pass
-- completed, a corpse noticed -- so a civilian who perceives nothing costs nothing,
-- and a quiet heist costs nothing at all.
--
-- THE GATE. There are several reasons the mod must stand down: switched off, a
-- client, a mission-owned civilian, an exhausted frame budget, a civilian with no
-- memory. Every one has to produce EXACTLY vanilla rather than nearly vanilla, so
-- they all funnel through one place and one value -- the identity intent.

local CI = _G.CivilianIntelligence
local U = CI.util

local CT = {}
CI.controller = CT

-- How long a remembered sighting still says something about where a threat is. Past
-- this the civilian knows somebody dangerous is around but not where -- which is
-- what a person would actually know, and refusing to pretend otherwise is what keeps
-- the hiding lever from becoming a wallhack.
CT.THREAT_FRESH_S = 8

function CT.now()
	local timer = rawget(_G, "TimerManager")
	if not timer then return 0 end
	local ok, t = U.try(function() return TimerManager:game():time() end)
	return (ok and U.is_finite(t)) and t or 0
end

local function group_ai_state()
	local managers = rawget(_G, "managers")
	local groupai = managers and managers.groupai
	if not groupai then return nil end
	return U.call(groupai, "state")
end

local function is_host()
	local network = rawget(_G, "Network")
	if not network then return true end -- no network layer: single player, so host
	return U.call(network, "is_server") and true or false
end

-- Whether the mod may act at all right now. Cheap, and checked before anything else
-- on every path.
function CT.active(cfg)
	if type(cfg) ~= "table" or not cfg.enabled then return false end
	return is_host()
end

--============================================================================
-- observation
--============================================================================

-- Record one percept against one civilian. The single write path into memory.
local function remember(data, p, cfg)
	local now = CT.now()

	-- The frame budget is claimed BEFORE any work, so an explosion that alerts a
	-- whole room degrades the tail of it to vanilla rather than costing a frame.
	if not CI.budget.take(now) then return nil end

	local entry = CI.registry.touch(data.key, data.unit, now)
	if not entry then return nil end

	CI.memory.observe(entry.mem, p.field, p.amount, now, cfg.half_life_s)

	-- A position is only ever stored when the percept carried one, and it only ever
	-- came from something the engine handed the civilian.
	if p.pos ~= nil then CI.memory.mark_threat(entry.mem, p.pos, now) end

	-- Amortised cleanup: one entry inspected per event. This is the whole of the
	-- mod's memory management, and it is why there is no sweep loop.
	CI.registry.sweep(now, cfg.half_life_s, rawget(_G, "alive"))

	return entry
end

-- Shared preamble for every observation path: the gate, then eligibility.
local function admit(data)
	local cfg = CI.config.snapshot()
	if not CT.active(cfg) then return nil end
	if not CI.percept.eligible(data) then return nil end
	return cfg
end

-- An alert vanilla's listener delivered to this civilian.
function CT.on_alert(data, alert_data)
	local cfg = admit(data)
	if not cfg then return end

	local p = CI.percept.from_alert(alert_data, cfg, data.unit)
	if p then remember(data, p, cfg) end
end

-- The civilian's detection pass has just run. Only its current attention object is
-- read, and only if vanilla marked it verified.
function CT.on_detection(data)
	local cfg = admit(data)
	if not cfg then return end

	local p = CI.percept.from_attention(data.attention_obj, cfg)
	if p then remember(data, p, cfg) end
end


--============================================================================
-- the decision
--============================================================================

-- What this civilian would like done differently, right now. Returns the identity
-- intent -- exactly vanilla -- whenever the mod has nothing to say, which includes
-- every stand-down reason and the very common case of a civilian who has perceived
-- nothing at all.
function CT.intent_for(data)
	local cfg = CI.config.snapshot()
	if not CT.active(cfg) then return CI.decide.identity(cfg) end
	if not CI.percept.eligible(data) then return CI.decide.identity(cfg) end

	local entry = CI.registry.get(data.key)
	if not entry then return CI.decide.identity(cfg) end

	local now = CT.now()

	-- This is the expensive path -- a world probe, a persona, a memory snapshot, an
	-- appraisal and a decision -- and it is reached from hook bodies that the
	-- observation budget never saw. Charging it here is what makes the frame ceiling
	-- an actual ceiling rather than a bound on the cheap half of the work.
	if not CI.budget.take(now) then return CI.decide.identity(cfg) end
	local world = CI.percept.world(group_ai_state())
	world.threat_fresh = CI.memory.threat_fresh(entry.mem, now, CT.THREAT_FRESH_S)

	local persona = CI.persona.for_key(data.key, cfg.variation)
	local appraisal = CI.appraisal.evaluate(
		CI.memory.snapshot(entry.mem, now, cfg.half_life_s), persona, cfg, world)

	entry.last_appraisal = appraisal -- kept for the debug dump only
	return CI.decide.decide(appraisal, persona, cfg)
end

--============================================================================
-- lifecycle
--============================================================================

-- Seed the per-heist generator. The level id makes a run reproducible: the same
-- heist gives the same civilians the same personalities, which is what makes a bug
-- report actionable. A level the mod cannot name still gets a fixed fallback -- a
-- reproducible unknown beats a clock-based one.
local function seed_for_heist()
	local level_id = U.get(rawget(_G, "Global"), "level_data", "level_id")
	if level_id == nil then
		local managers = rawget(_G, "managers")
		level_id = managers and U.call(managers.job, "current_level_id") or nil
	end
	CI.rng:seed_from(level_id)
	return level_id
end

function CT.on_simulation_started()
	CI.registry.reset()
	CI.persona.reset()
	CI.budget.reset(CI.config.get("max_events_per_frame"))

	local level_id = seed_for_heist()
	CI.log:info("session ready on '%s'", tostring(level_id))
end

function CT.on_simulation_ended()
	CI.registry.reset()
	CI.persona.reset()
	CI.rng:reset()
end

CT.reset = CT.on_simulation_ended
