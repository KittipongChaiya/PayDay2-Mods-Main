-- Enhanced Team AI (loud) :: positioning cadence adapter  [seam S2]
--
--   TeamAILogicAssault._upd_enemy_detection(data, is_synchronous)
--
-- Team-AI exclusive. Vanilla re-evaluates cover on a fixed two-second timer
-- (TeamAILogicAssault._COVER_CHK_INTERVAL), which is fine while a fight is
-- static and much too slow the moment it is not: a bot told to engage something
-- new keeps standing behind cover chosen for the previous target.
--
-- So this does one small thing: when the commander changes a bot's focus, bring
-- that existing timer forward. It does not add a check, a search or a path --
-- it moves the engine's own next check earlier, once, and never closer than
-- MIN_COVER_INTERVAL, because re-pathing every frame is a stutter, not a tactic.
--
-- Positioning follows targeting for free as a consequence: CopLogicAttack's
-- cover search picks cover relative to `data.attention_obj`, which seam S1 has
-- already pointed at the right enemy.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log

local Cad = {}

-- The floor on how soon the next cover evaluation may happen.
Cad.MIN_COVER_INTERVAL = 0.5

-- Last focus we acted on, per bot. Keyed by the engine's unit key; pruned by the
-- controller alongside the blackboard.
Cad._last_focus = {}


function Cad.prune(live_keys)
	for key in pairs(Cad._last_focus) do
		if not live_keys[key] then Cad._last_focus[key] = nil end
	end
end

function Cad.wrap(original)
	return function(data, ...)
		original(data, ...)

		local gate = ETAL.gate
		if not (gate and gate:is_open()) then return end

		local config = ETAL.config
		if config and not config:get("positioning") then return end

		local unit = data and data.unit
		local my_data = data and data.internal_data
		if not unit or type(my_data) ~= "table" then return end

		local bot_key = unit:key()
		local advice = ETAL.blackboard:advice(bot_key, data.t)
		if not advice or not advice.focus_key then return end

		-- Only a CHANGE of focus is news. Re-arming the timer on every detection
		-- cycle would keep a bot permanently about to reposition.
		if Cad._last_focus[bot_key] == advice.focus_key then return end
		Cad._last_focus[bot_key] = advice.focus_key

		local earliest = (data.t or 0) + Cad.MIN_COVER_INTERVAL
		local current = my_data.cover_chk_t
		if type(current) ~= "number" or current > earliest then
			my_data.cover_chk_t = earliest
			if L then L:trace(L.SUB.tactics, "cover re-check pulled forward for %s", tostring(bot_key)) end
		end
	end
end

function Cad.register()
	local patch = ETAL.patch
	if not patch then return false end
	return patch:register("TeamAILogicAssault", "_upd_enemy_detection", Cad.wrap)
end

if ETAL then ETAL.cadence = Cad end
Cad.register()

return Cad
