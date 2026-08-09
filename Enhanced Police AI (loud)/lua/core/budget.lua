-- Enhanced Police AI :: the performance budget
--
-- The analysis runs inside the AI director's queued task, which is engine code on
-- the main thread. It runs at roughly 0.5 Hz and is linear in squads, crew and
-- areas, so on any normal map it is not measurable -- but "any normal map" is not
-- a guarantee, and a mod that can drop a frame on a busy heist is a mod that gets
-- uninstalled.
--
-- So there is a ladder, and vanilla behaviour is the bottom rung of it:
--
--   FULL     the whole analysis;
--   REDUCED  the picture is partial, so the parts that need a complete one --
--            choosing flanking axes, judging a stall -- are withdrawn, and the
--            force still fixes and assaults coherently;
--   VANILLA  far past the budget: do nothing this cycle. Vanilla is always
--            available and always correct, so standing down costs only the
--            improvement, never the game.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local B = {}
EPA.budget = B

B.TIER = {
	FULL = "full",
	REDUCED = "reduced",
	VANILLA = "vanilla",
}

B.TIER_NAMES = {}
for _, name in pairs(B.TIER) do B.TIER_NAMES[name] = true end

-- How far past the configured budget counts as an overload rather than a busy map.
B.OVERLOAD_FACTOR = 2

function B.tier(snap, config)
	-- No snapshot means no basis for a decision, and guessing on the AI thread is
	-- exactly the wrong instinct.
	if type(snap) ~= "table" or type(snap.counts) ~= "table" then
		return B.TIER.VANILLA
	end

	local budget = U.num(config.get("budget_groups"), 24)
	if U.num(snap.counts.groups_total, 0) > budget * B.OVERLOAD_FACTOR then
		return B.TIER.VANILLA
	end

	if snap.truncated then
		return B.TIER.REDUCED
	end

	return B.TIER.FULL
end

-- Settings the reduced tier withholds, and what it withholds them to. Everything
-- absent from this table is passed straight through.
local REDUCED_OVERRIDES = {
	breaching = false,
}

-- A read-only view of the settings for a tier. FULL returns the real config, so
-- the common case allocates nothing. A view's set() is deliberately inert: a
-- degraded cycle must never be able to write the user's settings.
function B.degrade(config, tier)
	if tier ~= B.TIER.REDUCED then return config end

	return {
		get = function(key)
			local override = REDUCED_OVERRIDES[key]
			if override ~= nil then return override end
			return config.get(key)
		end,
		set = function() return nil end,
		spec = config.spec,
	}
end

return B
