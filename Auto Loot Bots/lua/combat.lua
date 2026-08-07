-- Auto Loot Bots :: ALB.combat -- DEPRECATED compatibility shim (v5.7)
--
-- WHAT HAPPENED. Until v5.6 this file was "the combat decision core": a pure
-- library holding crew geometry, bot spacing, a danger-level test and a cover
-- picker. v5.7 split it along the line it should always have had:
--
--   spread_point, spread_index, separate  ->  ALB.placement   (nav/placement.lua)
--   centroid                              ->  ALB.survival.crew_centre
--   pick_cover                            ->  ALB.survival.retreat_point
--   is_elevated                           ->  ALB.danger.is_elevated
--
-- None of those is a combat decision. Spacing bots so they do not stand in each
-- other applies just as much at a drop-off as under fire; "go to the least
-- dangerous of these points" is emergency retreat, not cover evaluation. Keeping
-- them under a name that said `combat` is a large part of how the mod ended up
-- owning decisions it never meant to make.
--
-- WHY THIS FILE STILL EXISTS. `ALB.combat` was a reachable global for five
-- versions. Deleting it outright would break any mod that read it, for no gain
-- beyond a shorter file list. Every function below forwards to its new home with
-- identical behaviour, and the first use logs where to go instead.
--
-- This shim is scheduled for removal, and the condition for removing it is stated
-- rather than left to judgement: it goes once `docs/MIGRATION-v5.7.md` has shipped
-- in a tagged release and no known consumer still reads `ALB.combat`.
--
-- NOTHING NEW MAY BE ADDED HERE. New code calls the modules directly; the contract
-- boundary test in tests/test_contract_boundary.lua fails the build if a shipped
-- module reaches for `ALB.combat` instead of its replacement.

local ALB = _G.AutoLootBots

ALB.combat = ALB.combat or {}
local CB = ALB.combat

-- Warn once per session, not once per call: this sits on paths that run several
-- times a second, and a deprecation notice that floods the log is a deprecation
-- notice nobody reads. A statement with no return value anyone reads --
-- instrumentation must never be able to influence control flow.
local warned = false
local function deprecated(old, replacement)
	if warned then return end
	warned = true
	local L = ALB.logger
	if L and L.warn then
		L:warn(L.SUB.combat, nil,
			"ALB.combat.%s is deprecated -- use %s (see docs/MIGRATION-v5.7.md)",
			tostring(old), tostring(replacement))
	end
end

function CB.centroid(positions)
	deprecated("centroid", "ALB.survival.crew_centre")
	return ALB.survival.crew_centre(positions)
end

function CB.spread_point(pos, index, count, radius)
	deprecated("spread_point", "ALB.placement.spread_point")
	return ALB.placement.spread_point(pos, index, count, radius)
end

function CB.spread_index(bot_key, keys)
	deprecated("spread_index", "ALB.placement.spread_index")
	return ALB.placement.spread_index(bot_key, keys)
end

function CB.separate(pos, claims, opts)
	deprecated("separate", "ALB.placement.separate")
	return ALB.placement.separate(pos, claims, opts)
end

function CB.is_elevated(level)
	deprecated("is_elevated", "ALB.danger.is_elevated")
	return ALB.danger.is_elevated(level)
end

function CB.pick_cover(points, danger_fn, anchor, opts)
	-- Renamed as well as moved. `pick_cover` reads as tactical cover evaluation,
	-- which this never did: it is a scalar comparison over candidate points, with
	-- no sightlines and no notion of a position being good to shoot from.
	deprecated("pick_cover", "ALB.survival.retreat_point")
	return ALB.survival.retreat_point(points, danger_fn, anchor, opts)
end

return CB
