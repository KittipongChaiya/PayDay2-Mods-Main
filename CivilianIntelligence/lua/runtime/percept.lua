-- Civilian Intelligence :: perception
--
-- The engine boundary, and the module where the mod's central fairness claim is
-- either true or false. Everything a civilian ever comes to believe enters through
-- here, and it may only enter from four places:
--
--   1. AN ALERT VANILLA'S OWN LISTENER DELIVERED. By the time the mod sees it, the
--      engine has already applied the alert's radius, the civilian's access filter,
--      and an obstruction check. The mod is told what the civilian heard; it never
--      asks what happened.
--   2. A DETECTION VANILLA MARKED IDENTIFIED AND VERIFIED. Verified means the
--      detection pass confirmed line of sight with a ray. An unverified detection is
--      a suspicion the engine has not yet confirmed, and acting on one would be a
--      civilian reacting to somebody they have not actually seen.
--   3. THE CORPSE NOTICE. The attention system raises it after applying field of
--      view, range and a visibility ray -- and vanilla's handler is `return`.
--   4. THREE GLOBAL FACTS. Whether the alarm has been raised, whether weapons are
--      hot, whether the heist is still quiet. These are things nobody in the
--      building could fail to know, and none of them is positional.
--
-- What is NOT here is the point: no iteration of the criminals, no rays of its own,
-- no reading anyone's position. A boundary test enforces that mechanically, because
-- a violation would be invisible from inside the game.

local CI = _G.CivilianIntelligence
local U = CI.util

local PC = {}
CI.percept = PC

-- How each vanilla alert type maps into the memory channels.
--
-- Violence heard -- gunfire, blasts, fire, aggression -- is first-hand evidence that
-- something is happening. Another civilian's panic is second-hand: it says someone
-- ELSE believes something, which is worth less and is weighted accordingly.
--
-- Three vanilla alert types are deliberately absent:
--   footstep       vanilla propagates these for stealth detection. Treating them as
--                  evidence would make every civilian suspicious of anyone walking.
--   vo_intimidate  being shouted at is handled by the compliance lever. If it also
--                  fed confidence, intimidating a civilian would help convince them
--                  a robbery was underway, which is backwards.
--   vo_cbt         NOT a percept. CivilianLogicIdle._upd_detection synthesises
--                  `{"vo_cbt", data.m_pos}` and calls on_alert on ITSELF every
--                  detection pass (civilianlogicidle.lua:397-411), and separately
--                  re-routes its own attention object through on_alert as vo_cbt
--                  (:381-390). Mapping it to a channel meant a civilian accruing
--                  evidence from its own internal function calls, and recording its
--                  own position as the threat. Real sightings arrive through
--                  from_attention, which is where the engine's verification lives.
PC.ALERT_MAP = {
	bullet = "gunfire",
	explosion = "gunfire",
	fire = "gunfire",
	aggression = "gunfire",
	vo_distress = "distress",
}

-- Channels that describe somebody ELSE's state rather than something witnessed.
-- These require a source unit: an alert with no attributable source cannot be
-- second-hand evidence, because there is no first hand.
local SECOND_HAND = { distress = true }

-- Which config gain each channel is worth.
local GAIN = {
	gunfire = "gain_gunfire",
	distress = "gain_distress",
	sight = "gain_sight",
}

-- Snapshot a position the engine handed us.
--
-- EVERY position in this codebase is a live mvector the engine mutates in place --
-- data.m_pos is unit:movement():m_pos() (copbrain.lua:424), attention positions come
-- from handler:get_ground_m_pos()/get_detection_m_pos() (coplogicbase.lua:776, 819),
-- and alert epicentres are m_head_pos(). Storing the reference would mean the
-- remembered position silently tracked the criminal around the map forever, which is
-- precisely the omniscience this mod forbids. It has to be copied at the boundary.
--
-- mvector3.copy is the engine's own primitive (used e.g. at
-- huskserversyncedciviliandamage.lua:19). Without it -- headless, or a build that
-- does not expose it -- a plain array copy covers the test stand-ins, and anything
-- else yields nil rather than a reference we cannot prove is stable.
function PC.snapshot_pos(pos)
	if pos == nil then return nil end

	local mvec = rawget(_G, "mvector3")
	local copy = mvec and rawget(mvec, "copy")
	if type(copy) == "function" then
		local ok, out = U.try(copy, pos)
		if ok and out ~= nil then return out end
	end

	if type(pos) == "table" then
		local out = {}
		for i = 1, 3 do out[i] = pos[i] end
		return out
	end

	return nil
end

-- AIAttentionObject.REACT_SCARED in a stock build. Read from the engine at call time
-- so a build that renumbers the reactions is followed rather than overridden; this
-- is only the fallback for a build that does not expose them at all.
PC.REACT_SCARED_FALLBACK = 6

function PC.react_scared()
	local constants = rawget(_G, "AIAttentionObject")
	local v = U.num(U.get(constants, "REACT_SCARED"), nil)
	return v or PC.REACT_SCARED_FALLBACK
end

local function weighted(field, cfg)
	local amount = U.num(cfg and cfg[GAIN[field]], nil)
	if amount == nil or amount <= 0 then return nil end
	return amount
end

-- Classify one alert. Returns nil when the alert carries no evidence, which is the
-- common case and must stay cheap.
--
-- `self_unit` is the civilian receiving the alert. It is required to reject
-- self-generated alerts: vanilla routes a civilian's own state changes back through
-- on_alert, and treating those as perception meant a civilian convincing itself.
function PC.from_alert(alert_data, cfg, self_unit)
	if type(alert_data) ~= "table" then return nil end

	local kind = alert_data[1]
	if type(kind) ~= "string" then return nil end

	local field = PC.ALERT_MAP[kind]
	if not field then return nil end

	-- alert_data[5] is the unit that caused the alert. A civilian is not evidence to
	-- itself, whatever the alert claims to be.
	local source = alert_data[5]
	if source ~= nil and self_unit ~= nil and source == self_unit then return nil end

	-- Second-hand evidence needs a first hand. An unattributed distress alert cannot
	-- be somebody else's panic.
	if SECOND_HAND[field] and source == nil then return nil end

	local amount = weighted(field, cfg)
	if not amount then return nil end

	-- The epicentre is copied, never referenced. An alert without one yields a
	-- percept without one: a position is never invented.
	return { field = field, amount = amount, pos = PC.snapshot_pos(alert_data[2]) }
end

-- Classify one of the civilian's own detections. `att` is an entry of
-- data.detected_attention_objects as CopLogicBase maintains it.
function PC.from_attention(att, cfg)
	if type(att) ~= "table" then return nil end

	-- Both flags are required, and this is the single most important condition in
	-- the mod. `identified` means the engine resolved what it is looking at;
	-- `verified` means it confirmed line of sight this pass.
	if not att.identified or not att.verified then return nil end

	local reaction = U.num(att.reaction, nil)
	if reaction == nil or reaction < PC.react_scared() then return nil end

	local amount = weighted("sight", cfg)
	if not amount then return nil end

	return { field = "sight", amount = amount, pos = PC.snapshot_pos(att.m_pos) }
end

-- The global facts. Every one is guarded and defaults to false rather than nil:
-- consumers branch on these directly, and a nil would be indistinguishable from
-- false while silently meaning "unknown".
function PC.world(state)
	return {
		alarm = U.call(state, "is_police_called") and true or false,
		weapons_hot = U.call(state, "enemy_weapons_hot") and true or false,
		whisper = U.call(state, "whisper_mode") and true or false,
	}
end

-- Whether the mod may reason about this civilian at all.
--
-- The exclusion that matters is `ignores_aggression`: safehouse NPCs, scripted props
-- and other mission-owned civilians carry it, and their behaviour is something a
-- mission script may depend on precisely. The mod does not touch them, does not
-- remember them, and does not appear in their decisions at all.
function PC.eligible(data)
	if type(data) ~= "table" then return false end

	local tweak = data.char_tweak
	if type(tweak) ~= "table" then return false end
	if tweak.ignores_aggression then return false end

	local unit = data.unit
	if unit == nil then return false end

	local is_alive = rawget(_G, "alive")
	if type(is_alive) == "function" then
		local ok, living = U.try(is_alive, unit)
		if not ok or not living then return false end
	end

	return true
end
