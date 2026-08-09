-- Enhanced Team AI (loud) :: geometry
--
-- Pure maths on plain {x, y, z} records. Nothing here touches the engine.
--
-- Positions are converted out of Vector3 exactly once per tick, in world/threats
-- and world/roster, and everything downstream works on the plain records. That
-- is partly for testability, but mostly because mvector3 calls are native
-- crossings: doing them once beats doing them inside every scoring comparison.

local ETAL = _G.EnhancedTeamAILoud
local Geo = {}

local sqrt = math.sqrt

-- Read an engine Vector3 (or anything with x/y/z) into a plain record.
function Geo.to_point(v)
	if v == nil then return nil end
	return { x = v.x or 0, y = v.y or 0, z = v.z or 0 }
end

function Geo.dist_sq(a, b)
	if not a or not b then return math.huge end
	local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
	return dx * dx + dy * dy + dz * dz
end

function Geo.dist(a, b)
	if not a or not b then return math.huge end
	return sqrt(Geo.dist_sq(a, b))
end

-- Ground-plane distance. A cop on the floor above is not far away in the sense
-- that matters for "who is near whom".
function Geo.flat_dist(a, b)
	if not a or not b then return math.huge end
	local dx, dy = a.x - b.x, a.y - b.y
	return sqrt(dx * dx + dy * dy)
end





if ETAL then ETAL.geometry = Geo end

return Geo
