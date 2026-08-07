-- Auto Loot Bots :: destination placement (v5.7)
--
-- Where to actually put a bot, once something else has decided roughly where it
-- should go. Three problems, none of which is about combat:
--
--   1. A crew that agrees on one point tries to stand in it. Bots arrive, crowd,
--      the point shifts because everyone moved, and they scatter -- the
--      cluster-and-separate loop seen in-game.
--   2. Two bots can pick BASE points that land near each other, and the navmesh
--      then snaps both into the same spot. Overlapping bots block each other's
--      line of fire: the forward bot's hitbox eats the rear bot's shots, which in
--      play looks like the rear bot deciding to stop firing.
--   3. A navmesh lookup returns the tracker's field_position() -- a point ON the
--      mesh -- and two requests inside one polygon come back as the SAME point.
--      Sending that straight to a bot throws away every lateral offset computed
--      upstream, so the crew stacks regardless.
--
-- WHY THIS IS NOT IN A COMBAT MODULE. Until v5.7 all of this lived in combat.lua
-- and behaviors/combat.lua, because taking cover was the first thing that needed
-- it. That was an accident of history: nothing here reasons about enemies, and the
-- same three problems apply to bots gathering at a drop-off or converging on a
-- drill. Problem 3 in particular was independently solved a second time inside the
-- interaction driver, which is what a shared concern living in the wrong place
-- looks like.
--
-- DETERMINISTIC THROUGHOUT. A random offset would move the target every scan and
-- merely trade a cluster loop for a jitter loop; a fixed slot per bot means the
-- destination stops moving once the crew composition does. Candidate searches walk
-- a fixed sequence for the same reason.
--
-- HEIGHT IS NEVER OFFSET. A horizontal miss is recoverable -- the caller retries
-- the exact point -- while a vertical one puts a bot inside a floor.
--
-- Pure: no engine access beyond Vector3/mvector3, which the headless harness
-- provides, so every function here is unit-tested directly.

local ALB = _G.AutoLootBots

ALB.placement = ALB.placement or {}
local PL = ALB.placement

-- Offset a destination onto a ring, so a crew that agrees on the same point
-- gathers NEAR it rather than onto it.
--
-- `index` is the bot's 1-based slot and `count` the crew size; together they space
-- the crew evenly around `pos`. A lone bot, or a zero radius, is the identity.
function PL.spread_point(pos, index, count, radius)
	if not pos then return nil end
	if not count or count <= 1 then return pos end
	if not radius or radius <= 0 then return pos end
	local angle = (2 * math.pi) * (((index or 1) - 1) % count) / count
	return Vector3(pos.x + math.cos(angle) * radius,
		pos.y + math.sin(angle) * radius,
		pos.z)
end

-- A bot's stable 1-based slot among `keys`.
--
-- Ordering is over `tostring` projections, never the raw keys: those are userdata
-- in-engine with no `<` operator, and sorting them raises inside a pcall-guarded
-- tick, which shows up as the layer silently doing nothing. Falls back to slot 1
-- for a bot that is not in the list, which simply leaves it un-offset.
function PL.spread_index(bot_key, keys)
	if bot_key == nil or type(keys) ~= "table" or #keys == 0 then return 1 end
	local projected = {}
	for i = 1, #keys do projected[i] = tostring(keys[i]) end
	table.sort(projected)
	local mine = tostring(bot_key)
	for i = 1, #projected do
		if projected[i] == mine then return i end
	end
	return 1
end

local function far_enough(pos, claims, gap)
	for i = 1, #claims do
		local c = claims[i]
		if c and mvector3.distance(pos, c) < gap then return false end
	end
	return true
end

-- Push `pos` sideways until it is at least `gap` from every already-claimed
-- destination.
--
-- The ring offset above is deterministic per bot, but two bots can still choose
-- BASE points that land near each other. Candidates are tried in a fixed order
-- (eight compass directions, then wider rings), so the same claims always yield
-- the same answer. If everything is crowded the original point is returned rather
-- than nothing -- a slightly tight destination beats no destination.
function PL.separate(pos, claims, opts)
	if not pos then return nil end
	claims = claims or {}
	if #claims == 0 then return pos end
	opts = opts or {}
	local gap = opts.gap or 300
	if far_enough(pos, claims, gap) then return pos end

	local rings = opts.rings or 2
	local sectors = opts.sectors or 8
	for ring = 1, rings do
		local radius = gap * ring
		for i = 0, sectors - 1 do
			local angle = (2 * math.pi) * i / sectors
			local cand = Vector3(pos.x + math.cos(angle) * radius,
				pos.y + math.sin(angle) * radius, pos.z)
			if far_enough(cand, claims, gap) then return cand end
		end
	end
	return pos
end

-- THE NAVMESH CENTRE-SNAP RULE, stated once.
--
-- `nav.data_from_pos` answers with the tracker's field_position(): a point on the
-- mesh, and the SAME point for every request inside one polygon. Using it whole
-- discards the lateral offsets the two functions above just computed, so the crew
-- stacks anyway.
--
-- So: keep the horizontal position that was asked for, and take only the FLOOR
-- HEIGHT from the mesh. Reachability is still entirely the navmesh's call -- the
-- nav_seg and area come from the lookup, and a request that did not resolve at all
-- is the caller's problem, not this function's.
--
-- Returns nil when either input is missing, so a caller that skipped its lookup
-- cannot accidentally send a bot to a point with no floor.
function PL.mesh_point(requested, nav_data)
	if not requested or not nav_data or not nav_data.pos then return nil end
	return Vector3(requested.x, requested.y, nav_data.pos.z)
end

return PL
