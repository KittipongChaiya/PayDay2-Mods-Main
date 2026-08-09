-- Enhanced Police AI :: threat evaluation
--
-- Answers one question: of everyone the police can see, who is actually carrying
-- the fight? Vanilla pressures whoever is nearest, which is why a competent crew
-- can park one player on the objective and let the rest work uninterrupted. This
-- scores every crew member so the coordinator can put the pressure where it is
-- worth spending.
--
-- Four signals, each saturating so no single one can dominate:
--
--   isolation  -- a player without crew alongside is the opportunity;
--   exposure   -- police already in contact with them means pressure is cheap;
--   objective  -- a player contesting the assault target is the fight itself;
--   unpressured -- a player nobody is currently engaging is the one free to work.
--
-- Every one of those comes from a field the engine actually maintains. An earlier
-- version weighted a crew member's health_ratio, which does not exist on a
-- GroupAIState criminal record (groupaistatebase.lua:1578-1597) -- so a fifth of
-- the score was permanently zero. engaged_force replaced it: the engine keeps it
-- current at :1222 and :1231.
--
-- Pure: reads a snapshot table, returns numbers. No engine access, no clock, no
-- randomness -- the same snapshot always scores identically (I5).

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local TH = {}
EPA.threat = TH

-- Relative worth of each signal. They sum to 1, so a score is always in [0, 1]
-- and stays comparable across heists, crew sizes and difficulties.
TH.WEIGHTS = {
	isolation = 0.3,
	exposure = 0.2,
	objective = 0.3,
	unpressured = 0.2,
}

-- Saturation scales: the value at which a signal is worth half its weight.
TH.SCALE = {
	crew_alongside = 1.5,  -- one companion already halves the isolation bonus
	police_present = 3,    -- three police in contact is meaningful pressure
	engaged_force = 3,     -- three enemies already on them is real pressure
}

-- A downed player is not worthless -- finishing them off ends the fight faster --
-- but they must never outrank someone still shooting.
TH.DOWNED_FACTOR = 0.25

function TH.score_criminal(crew, snap)
	if type(crew) ~= "table" then return 0 end
	-- Ammo bags and doctor bags occupy areas and would otherwise read as targets.
	if crew.is_deployable then return 0 end

	local areas = type(snap) == "table" and snap.areas or {}
	local area = crew.area_id and areas[crew.area_id]

	-- Isolation: how alone they are in their own room. `criminal_count` includes
	-- this crew member, so the companions are one fewer.
	local companions = math.max(U.num(area and area.criminal_count, 1) - 1, 0)
	local isolation = 1 - U.saturate(companions, TH.SCALE.crew_alongside)

	-- Exposure: police already in the room means pressure costs no repositioning.
	local exposure = U.saturate(U.num(area and area.police_count, 0), TH.SCALE.police_present)

	-- Objective: the assault's own primary target area is where the heist is won.
	local objective = 0
	if snap and snap.target_area_id and crew.area_id == snap.target_area_id then
		objective = 1
	elseif area and area.neighbours then
		for i = 1, #area.neighbours do
			if area.neighbours[i] == (snap and snap.target_area_id) then
				objective = 0.5
				break
			end
		end
	end

	-- Unpressured: a crew member nobody is currently engaging is the one still
	-- free to revive, carry and shoot. Pressure is worth more where there is none.
	local unpressured = 1 - U.saturate(U.num(crew.engaged_force, 0), TH.SCALE.engaged_force)

	local W = TH.WEIGHTS
	local score = isolation * W.isolation
		+ exposure * W.exposure
		+ objective * W.objective
		+ unpressured * W.unpressured

	if not crew.active then
		score = score * TH.DOWNED_FACTOR
	end

	-- Rounded so that scores which differ only by float noise compare equal and
	-- fall through to the stable key tie-break below.
	return U.round_to(U.clamp(score, 0, 1), 0.0001)
end

-- Every crew member worth attacking, best first. Ties break on the key, so the
-- ordering is total and reproducible rather than dependent on pairs().
function TH.rank_criminals(snap)
	local ranked = {}
	if type(snap) ~= "table" then return ranked end

	local scores = {}
	for _, key in ipairs(snap.criminal_order or {}) do
		local crew = snap.criminals[key]
		local score = TH.score_criminal(crew, snap)
		if score > 0 then
			ranked[#ranked + 1] = key
			scores[key] = score
		end
	end

	table.sort(ranked, function(a, b)
		if scores[a] ~= scores[b] then return scores[a] > scores[b] end
		return tostring(a) < tostring(b)
	end)

	return ranked, scores
end

function TH.primary_target(snap)
	local ranked = TH.rank_criminals(snap)
	return ranked[1]
end

-- How contested an area is, for judging whether an approach is worth making. This
-- is deliberately not the inverse of the criminal score: an area is dangerous
-- because of the crew in it, not because of who they are.
function TH.score_area(area, snap)
	if type(area) ~= "table" then return 0 end
	local crew_here = U.num(area.criminal_count, 0)
	local danger = U.saturate(crew_here, 2)
	if snap and snap.target_area_id == area.id then
		danger = math.max(danger, 0.5)
	end
	return U.round_to(U.clamp(danger, 0, 1), 0.0001)
end

return TH
