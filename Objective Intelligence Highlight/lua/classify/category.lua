-- Objective Intelligence Highlight :: category resolution
--
-- Turns "what is this interaction" plus "what does it cause" plus "what is the
-- game currently asking for" into the one thing the presentation layer needs: a
-- category, which is to say a colour.
--
-- The precedence order is fixed and total, so a target can never be two colours
-- and the answer never depends on table iteration order:
--
--   completed  -- already used; shown only if the player asked to see them
--   escape     -- triggering this ends the heist
--   collectible-- something you pick up and carry away
--   primary    -- advances an objective the HUD is showing right now
--   secondary  -- advances an objective the game knows about but is not showing
--   optional   -- pays out (loot, XP, an achievement) without advancing the plot
--   nil        -- nothing generic says this matters; it is left alone
--
-- Returning nil is a first-class answer. An interaction the generic rules cannot
-- place is not highlighted and not guessed at.
--
-- Pure: every input arrives in the context table.

local OIH = _G.ObjectiveIntel
local C = OIH.const

OIH.classify_category = OIH.classify_category or {}
local Category = OIH.classify_category

local CAT = C.CATEGORY
local EMPTY = {}

-- ctx fields:
--   is_pickup    -- from classify_interaction
--   kinds        -- kind set from the reachability walk
--   objectives   -- objective id -> element state, from the same walk
--   is_active    -- function(objective_id) -> boolean
--   completed    -- true when this target has already been used
function Category.resolve(ctx)
	ctx = type(ctx) == "table" and ctx or EMPTY
	local kinds = type(ctx.kinds) == "table" and ctx.kinds or EMPTY
	local objectives = type(ctx.objectives) == "table" and ctx.objectives or EMPTY

	if ctx.completed then
		return CAT.COMPLETED
	end

	-- Ending the heist outranks everything else it might also do.
	if kinds.mission_end then
		return CAT.ESCAPE
	end

	-- A collectible is a collectible even when it is also an objective step --
	-- that is the distinction the mod is asked to draw, and the item's own colour
	-- is the more useful one to show on it.
	if ctx.is_pickup then
		return CAT.COLLECTIBLE
	end

	if kinds.objective then
		local is_active = type(ctx.is_active) == "function" and ctx.is_active or nil
		if is_active then
			for objective_id in pairs(objectives) do
				local ok, active = pcall(is_active, objective_id)
				if ok and active then
					return CAT.PRIMARY
				end
			end
		end
		-- The chain reaches an objective element, but not one the HUD is currently
		-- tracking: a step that moves the heist along without being *the* task.
		return CAT.SECONDARY
	end

	-- The mission is pointing a waypoint at whatever this leads to, which is the
	-- game itself saying "go here" without a formal objective element.
	if kinds.waypoint then
		return CAT.SECONDARY
	end

	if kinds.loot or kinds.achievement or kinds.value then
		return CAT.OPTIONAL
	end

	return nil
end

return Category
