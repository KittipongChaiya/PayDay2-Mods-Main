-- Auto Loot Bots :: reservation manager (v3)
--
-- The independent "reservation" manager from the v3 architecture. It is a thin,
-- clean facade over the v2 assignment index (ALB.assignment: one bag per bot /
-- one bot per bag, plus anti-loop deposit counters, all untouched) and adds
-- CONGESTION accounting: how many active jobs currently target each drop-off
-- area. The planner uses this to spread deliveries out instead of piling several
-- bots onto the same drop-off, and later phases use it for collision avoidance.

local ALB = _G.AutoLootBots

ALB.reservation = ALB.reservation or ALB.Manager.new("reservation")
local RES = ALB.reservation

-- Facade over the v2 reservation index (kept so callers can depend on the
-- "reservation manager" abstraction rather than the raw table).
function RES:reserve(bag_key, bot_key) return ALB.assignment:reserve(bag_key, bot_key) end
function RES:release_bag(bag_key) return ALB.assignment:release_bag(bag_key) end
function RES:is_bag_reserved(bag_key) return ALB.assignment:is_bag_reserved(bag_key) end
function RES:reserver_of(bag_key) return ALB.assignment:reserver_of(bag_key) end

-- Identity of a drop-off for congestion bucketing: its nav segment when known,
-- else a coarse position bucket, so nearby drop-offs share a bucket.
function RES._dest_key(dest)
	if not dest then return nil end
	if dest.nav and dest.nav.nav_seg then return "seg:" .. tostring(dest.nav.nav_seg) end
	local p = dest.pos or (dest.nav and dest.nav.pos)
	if p then return "p:" .. math.floor(p.x / 200) .. "_" .. math.floor(p.y / 200) end
	return nil
end

-- Build a { dest_key -> count } map of how many active jobs currently head to
-- each drop-off area. Computed once per scan by the scheduler.
function RES:build_congestion()
	local map = {}
	local jobs = ALB.jobs and ALB.jobs.by_bot
	if not jobs then return map end
	for _, job in pairs(jobs) do
		local key = RES._dest_key(job.dest)
		if key then map[key] = (map[key] or 0) + 1 end
	end
	return map
end

-- Congestion at a specific destination given a prebuilt map.
function RES.congestion_of(map, dest)
	local key = RES._dest_key(dest)
	return (key and map[key]) or 0
end

if ALB.registry then ALB.registry:register(RES) end
