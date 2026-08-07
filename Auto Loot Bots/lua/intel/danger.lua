-- Auto Loot Bots :: the danger authority (v5.7)
--
-- WHY THIS EXISTS
--
-- By v5.6 the mod had two danger fields and no agreement about which one to ask.
-- `managers/threat.lua` answers "how many enemies are near this point right now";
-- `intel/influence.lua` answers the same question with memory, prediction and a
-- friendly layer. Both are legitimate. The problem was that every consumer picked
-- for itself and wrote its own fallback chain:
--
--   * intent.lua tried influence, then threat, then gave up (its own pcall pair);
--   * the combat behaviours went straight to threat;
--   * the world model read threat's level and intensity;
--   * mission planning and arbitration then compared that level against their own
--     inline "high" / "medium" string tests;
--   * threat.lua itself carried a second thresholding helper (`is_dangerous`).
--
-- Five places deciding what "dangerous" means, three of them able to disagree in
-- the same scan. This module is the one place that decides.
--
-- TWO QUESTIONS, NOT ONE. Collapsing both maps into a single number would be a
-- worse answer, not a simpler one -- "is this spot dangerous right now" and "has
-- this ground been dangerous lately" are different questions with different right
-- answers, and consumers genuinely need both:
--
--   at(pos)            INSTANTANEOUS. What is here now. Used to decide whether a
--                      bot must move -- the decision has to follow reality, not a
--                      memory of it.
--   sustained_at(pos)  WITH MEMORY. What has been here recently. Used to read a
--                      situation -- a player who just walked out of a firefight is
--                      still fighting.
--
-- Each has exactly one implementation and one fallback chain, defined here.
--
-- NO SMOOTHING HERE, deliberately. The obvious extra is a hysteresis band on the
-- level so it cannot flip back and forth. It is not built, for two reasons: the
-- influence map already owns temporal smoothing (adding a second would be the very
-- duplication this module exists to remove), and the level is computed once per
-- threat rebuild and read from a cached field, so every consumer in a scan already
-- sees the same value. A knob shipped at its neutral value is not a feature.
--
-- THE SUSPENSION HYSTERESIS IS SOMEWHERE ELSE. v5.7 suspends logistics above one
-- danger threshold and resumes below a lower one. That band is a policy about
-- interrupting work, not a property of the danger reading, and it lives with the
-- policy in providers/bridge.lua.
--
-- Plain library, not a manager: it holds no state and answers live from whichever
-- maps are running, exactly as ALB.staging and ALB.cost_model do. Every engine
-- read is guarded and fails safe -- an unavailable map reads as "safe", never as
-- an error, because a danger query that raises would take the scan down with it.

local ALB = _G.AutoLootBots

ALB.danger = ALB.danger or {}
local DG = ALB.danger

--============================================================================
-- pure core (headless-testable; no engine access below this banner)
--============================================================================

-- Map a numeric score to a level by ascending thresholds { low, medium, high }.
-- The single definition of the ladder: threat.lua's classifier now delegates here
-- rather than keeping its own copy.
function DG.classify(score, thresholds)
	thresholds = thresholds or {}
	score = score or 0
	if thresholds.high and score >= thresholds.high then return "high" end
	if thresholds.medium and score >= thresholds.medium then return "medium" end
	if thresholds.low and score >= thresholds.low then return "low" end
	return "safe"
end

-- Is `level` hot enough to react to? True at medium and high only.
--
-- This is the rule the v4 combat behaviours applied through `combat.is_elevated`,
-- kept identical: idle bots stay put while things are merely "low", so a calm
-- heist looks exactly as it did.
function DG.is_elevated(level)
	return level == "medium" or level == "high"
end

-- The least-dangerous of `points`, scored by `danger_fn`. Returns the point and
-- its score, or nil for an empty set.
--
-- Pure and injected rather than reading a map itself, so the caller states which
-- question it is asking (instant or sustained) instead of inheriting one.
function DG.safest(points, danger_fn)
	local best, best_score = nil, math.huge
	for i = 1, #(points or {}) do
		local score = (danger_fn and danger_fn(points[i])) or 0
		if score < best_score then
			best_score = score
			best = points[i]
		end
	end
	if not best then return nil end
	return best, best_score
end

--============================================================================
-- configuration
--============================================================================

-- Ascending intensity thresholds that map a weighted enemy count to a level.
function DG.intensity_thresholds()
	return (ALB.C and ALB.C.threat_intensity) or {}
end

-- Ascending point-danger thresholds. `medium` is the default "this spot is
-- dangerous" line, and is what is_hot() uses when the caller states no threshold.
function DG.point_thresholds()
	return (ALB.C and ALB.C.threat_danger) or {}
end

--============================================================================
-- live queries (each guarded; an absent or throwing map reads as safe)
--============================================================================

-- Run `fn` and return its result when it is a number; `fallback` otherwise. One
-- helper for every read below, so no single map can abort a query.
local function number_or(fn, fallback)
	local ok, v = pcall(fn)
	if ok and type(v) == "number" then return v end
	return fallback
end

local function has(manager, method)
	return manager ~= nil and type(manager[method]) == "function"
end

-- Overall combat intensity: the summed weight of every live enemy.
function DG.intensity()
	if not has(ALB.threat, "intensity") then return 0 end
	return number_or(function() return ALB.threat:intensity() end, 0)
end

-- The current threat level: "safe" | "low" | "medium" | "high".
function DG.level()
	if not has(ALB.threat, "level") then return "safe" end
	local ok, level = pcall(function() return ALB.threat:level() end)
	if ok and type(level) == "string" then return level end
	return "safe"
end

function DG.elevated()
	return DG.is_elevated(DG.level())
end

-- INSTANTANEOUS danger at a world position.
--
-- Threat only, with no fallback to the influence map -- and that is deliberate,
-- not an omission. The influence map's hostile layer is built FROM the threat
-- snapshot (influence.lua:_hostile_sources), so when threat is unavailable or
-- switched off, influence is empty too within a rebuild or two. A fallback would
-- be a fallback onto the same emptiness, dressed up as a second opinion.
function DG.at(pos)
	if not pos or not has(ALB.threat, "danger_at") then return 0 end
	return number_or(function() return ALB.threat:danger_at(pos) end, 0)
end

-- SUSTAINED danger at a world position: the same reading with memory.
--
-- Prefers the influence map, whose smoothing and half-life keep ground warm for a
-- beat after the shooting stops, and falls back to the raw snapshot when that
-- layer is off. This is the exact chain intent.lua carried privately.
function DG.sustained_at(pos)
	if not pos then return 0 end
	if has(ALB.influence, "danger_at") then
		local ok, d = pcall(function() return ALB.influence:danger_at(pos) end)
		if ok and type(d) == "number" then return d end
	end
	return DG.at(pos)
end

-- Where the danger is GOING: the influence map's predicted layer, sampled at the
-- lead time it was projected with. Zero when prediction is unavailable -- never
-- silently substituted with the present, which would defeat the point of asking.
function DG.predicted_at(pos)
	if not pos or not has(ALB.influence, "predicted_danger_at") then return 0 end
	return number_or(function() return ALB.influence:predicted_danger_at(pos) end, 0)
end

-- Is `pos` dangerous past a threshold? Defaults to the "medium" point-danger band,
-- which is the line the whole mod means by "dangerous" unless it says otherwise.
function DG.is_hot(pos, threshold)
	local limit = threshold
	if limit == nil then limit = DG.point_thresholds().medium or 1.5 end
	return DG.at(pos) >= limit
end

--============================================================================
-- provider services
--============================================================================
-- Sensing an external combat AI may want and should not have to rebuild. None of
-- these is consumed by Auto Loot Bots itself: they are combat-planning inputs, and
-- combat planning is not ours to do. They are published rather than deleted
-- because the sensing is already paid for.

-- Friendly presence at a point.
function DG.friendly_at(pos)
	if not pos or not has(ALB.influence, "friendly_at") then return 0 end
	return number_or(function() return ALB.influence:friendly_at(pos) end, 0)
end

-- Ground both sides hold: high where a fight is actually contested.
function DG.tension_at(pos)
	if not pos or not has(ALB.influence, "tension_at") then return 0 end
	return number_or(function() return ALB.influence:tension_at(pos) end, 0)
end

-- Who holds the ground: positive where friendlies outweigh enemies.
function DG.advantage_at(pos)
	if not pos or not has(ALB.influence, "advantage_at") then return 0 end
	return number_or(function() return ALB.influence:advantage_at(pos) end, 0)
end

-- Line of sight between two points, with the caller stating what an unknown answer
-- should be treated as. Unknown is a real answer here (the raycast budget is
-- finite), which is why the assumption has to be written at the call site.
function DG.clear(a, b, assume_when_unknown)
	if not (a and b) or not has(ALB.visibility, "clear") then
		return assume_when_unknown and true or false
	end
	local ok, v = pcall(function() return ALB.visibility:clear(a, b, assume_when_unknown) end)
	if ok and type(v) == "boolean" then return v end
	return assume_when_unknown and true or false
end

-- The live enemy snapshot, as a fresh list of { pos, type, unit, key }. Keys are
-- already string projections, so a consumer never has to touch the engine to
-- identify a unit across scans -- or to sort one, which would raise.
function DG.enemies()
	if not has(ALB.threat, "enemies") then return {} end
	local ok, list = pcall(function() return ALB.threat:enemies() end)
	if ok and type(list) == "table" then return list end
	return {}
end

-- The active special units in the last snapshot.
function DG.specials()
	if not has(ALB.threat, "specials") then return {} end
	local ok, list = pcall(function() return ALB.threat:specials() end)
	if ok and type(list) == "table" then return list end
	return {}
end

-- One readable line for the diagnostics dump.
function DG.describe()
	return string.format("%s (intensity %.1f)", DG.level(), DG.intensity())
end

return DG
