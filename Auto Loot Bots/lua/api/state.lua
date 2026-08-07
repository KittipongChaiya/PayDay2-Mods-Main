-- Auto Loot Bots :: the public state API (v5.7)
--
-- Everything an external combat AI is allowed to know about what Auto Loot Bots is
-- doing. This is the READ half; lua/api/control.lua is the write half, and between
-- them they are the entire supported surface. Anything else -- ALB.jobs,
-- ALB.blackboard, ALB.interaction, ALB.suspension -- is internal, and a mod that
-- reaches into it is on its own across versions.
--
-- THREE RULES, EACH FOR A REASON THAT BIT SOMEBODY
--
--  1. EVERY ANSWER IS A FRESH TABLE OF PLAIN VALUES. Never a live internal table.
--     Handing out `ALB.jobs.by_bot` would let another mod mutate the loot flow by
--     accident, and would break the moment the internal shape changed. The cost is
--     an allocation per query; the queries are not on a per-frame path.
--
--  2. THE API SPEAKS IN UNITS, NOT KEYS. `unit:key()` is engine userdata: it has
--     no `<` operator, it cannot be printed usefully, and it is our internal index.
--     Callers pass the unit they already have and get back a `key` field that is a
--     STRING, safe to log, compare and use as a table key. Nothing here ever hands
--     out a raw engine key.
--
--  3. NOTHING HERE CHANGES ANYTHING. Every function is a query. A provider that
--     wants Auto Loot Bots to stop doing something calls the control API and gets a
--     token, so that the stopping is accounted for and can be undone.
--
-- Guarded throughout: a subsystem that is absent or throwing contributes its empty
-- default. A provider asking a question must never be able to take the scan down,
-- and must never receive a half-built answer that looks complete.

local ALB = _G.AutoLootBots

ALB.api = ALB.api or {}
local API = ALB.api

-- The API contract version. Bumped only for a BREAKING change to the shapes
-- below; additive fields do not move it. A provider negotiates against this, not
-- against the mod version -- the mod ships far more often than its contract moves.
API.VERSION = 1

--============================================================================
-- helpers
--============================================================================

local function guarded(fn, fallback)
	local ok, res = pcall(fn)
	if ok and res ~= nil then return res end
	return fallback
end

-- A unit's internal key, or nil. The only place the API touches one.
local function key_of(unit)
	if unit == nil then return nil end
	local ok, k = pcall(function() return unit:key() end)
	if ok then return k end
	return nil
end

-- The string projection callers actually receive.
local function key_string(raw)
	if raw == nil then return nil end
	return tostring(raw)
end

API._key_of = key_of   -- shared with api/control.lua; not part of the contract

--============================================================================
-- identity
--============================================================================

function API.version()
	return {
		api = API.VERSION,
		mod = tostring(ALB.VERSION or "unknown"),
	}
end

--============================================================================
-- mission
--============================================================================

-- The mission at a glance: enough for a provider to know whether to do anything
-- at all, without it having to read the game itself.
function API.mission()
	local snap = guarded(function()
		return ALB.world_model and ALB.world_model:snapshot()
	end, nil)
	if type(snap) ~= "table" then
		return { in_heist = false, mode = "idle", loud = false,
			loose_bags = 0, destinations = 0, escape_available = false }
	end
	local escape = snap.escape or {}
	local loot = snap.loot or {}
	return {
		in_heist = snap.in_heist and true or false,
		mode = tostring(snap.mode or "idle"),
		loud = snap.loud and true or false,
		loose_bags = loot.loose or 0,
		destinations = snap.dests or 0,
		escape_available = escape.available and true or false,
	}
end

--============================================================================
-- crew
--============================================================================

-- One row per AI teammate: who it is, what it is holding, whether Auto Loot Bots
-- is currently driving it, and what it would go back to if released.
--
-- `unit` is the live engine unit, and it is here deliberately: a combat AI has to
-- act on something. Everything else in the row is a plain value.
function API.bot(unit)
	local raw = key_of(unit)
	if raw == nil then return nil end
	local suspended, reason, provider = false, nil, nil
	if ALB.suspension and ALB.suspension.is_suspended then
		local ok, yes, why, who = pcall(function() return ALB.suspension:is_suspended(raw) end)
		if ok then suspended, reason, provider = yes and true or false, why, who end
	end
	return {
		unit = unit,
		key = key_string(raw),
		carrying = guarded(function()
			return ALB.bots and ALB.bots.is_carrying(unit)
		end, false) and true or false,
		incapacitated = guarded(function()
			return ALB.bots and ALB.bots.is_incapacitated(unit)
		end, false) and true or false,
		player_commanded = guarded(function()
			return ALB.bots and ALB.bots.is_player_commanded(unit)
		end, false) and true or false,
		suspended = suspended,
		suspend_reason = reason and tostring(reason) or nil,
		suspend_provider = provider and tostring(provider) or nil,
		role = guarded(function()
			return ALB.teamwork and ALB.teamwork:role_of(raw)
		end, nil),
		resume_point = API.resume_point(unit),
	}
end

function API.crew()
	local units = guarded(function() return ALB.bots and ALB.bots.all_bots() end, {})
	local out = {}
	for i = 1, #units do
		local row = API.bot(units[i])
		if row then out[#out + 1] = row end
	end
	return out
end

--============================================================================
-- work in progress
--============================================================================

-- Every live loot job. `bag` is a string projection, not the bag unit: a provider
-- has no business acting on a bag Auto Loot Bots has reserved.
function API.tasks()
	local out = {}
	local jobs = ALB.jobs and ALB.jobs.by_bot
	if type(jobs) ~= "table" then return out end
	for bot_key, job in pairs(jobs) do
		out[#out + 1] = {
			id = job.id,
			bot = key_string(bot_key),
			bag = key_string(job.bag_key),
			phase = tostring(job.phase),
			destination = job.dest and tostring(job.dest.kind) or nil,
			staging = job.staging ~= nil,
			attempts = job.deliver_attempts or 0,
		}
	end
	table.sort(out, function(a, b) return (a.id or 0) < (b.id or 0) end)
	return out
end

-- What is reserved, and by whom. Two indexes because there are genuinely two: the
-- loot reservation table from v2, and the generalised blackboard claims from v4.
function API.reservations()
	local bags, claims = {}, {}
	local A = ALB.assignment
	if A and type(A.reserved) == "table" then
		for bag_key, bot_key in pairs(A.reserved) do
			bags[#bags + 1] = { bag = key_string(bag_key), bot = key_string(bot_key) }
		end
	end
	local BB = ALB.blackboard
	if BB and type(BB._owner) == "table" then
		for resource, owner in pairs(BB._owner) do
			local meta = BB.meta_of and BB:meta_of(resource) or nil
			claims[#claims + 1] = {
				resource = key_string(resource),
				owner = key_string(owner),
				intent = meta and meta.intent and tostring(meta.intent) or nil,
				since = meta and meta.since or nil,
			}
		end
	end
	-- Sorted on the string projections so the listing is stable between calls.
	table.sort(bags, function(a, b) return tostring(a.bag) < tostring(b.bag) end)
	table.sort(claims, function(a, b) return tostring(a.resource) < tostring(b.resource) end)
	return { bags = bags, claims = claims }
end

-- Live interaction instances: drills being restarted, ECMs being placed, and
-- anything a future definition adds.
function API.interactions(now)
	return guarded(function()
		return ALB.interaction and ALB.interaction:status(now or 0)
	end, {})
end

-- Which bots are holding a bag right now. The single most important thing for a
-- combat AI to know before it decides to move somebody: a carrier that dies drops
-- the loot where it falls.
function API.carried()
	local out = {}
	local units = guarded(function() return ALB.bots and ALB.bots.carrying_bots() end, {})
	for i = 1, #units do
		local unit = units[i]
		local raw = key_of(unit)
		local job = raw ~= nil and ALB.jobs and ALB.jobs.by_bot and ALB.jobs.by_bot[raw] or nil
		out[#out + 1] = {
			unit = unit,
			key = key_string(raw),
			bag = job and key_string(job.bag_key) or nil,
			phase = job and tostring(job.phase) or nil,
			destination = job and job.dest and tostring(job.dest.kind) or nil,
		}
	end
	return out
end

-- What `unit` would go back to if it were released this instant. Always a table
-- with a `kind`; see docs/COMBAT-API.md for the shapes.
function API.resume_point(unit)
	local raw = key_of(unit)
	if not (ALB.suspension and ALB.suspension.resume_point) then return { kind = "idle" } end
	return guarded(function() return ALB.suspension:resume_point(raw) end, { kind = "idle" })
end

--============================================================================
-- danger
--============================================================================

-- The overall picture. Everything positional is a separate call, because sampling
-- a field at a point is a per-query cost and bundling it here would charge every
-- caller for readings most of them do not want.
function API.danger()
	if not ALB.danger then return { level = "safe", intensity = 0 } end
	return {
		level = guarded(function() return ALB.danger.level() end, "safe"),
		intensity = guarded(function() return ALB.danger.intensity() end, 0),
		elevated = guarded(function() return ALB.danger.elevated() end, false) and true or false,
	}
end

-- Instantaneous danger: what is at this point now.
function API.danger_at(pos)
	if not ALB.danger then return 0 end
	return guarded(function() return ALB.danger.at(pos) end, 0)
end

-- Danger with memory: what has been at this point recently.
function API.sustained_danger_at(pos)
	if not ALB.danger then return 0 end
	return guarded(function() return ALB.danger.sustained_at(pos) end, 0)
end

-- Where the danger is going, projected along tracked enemy velocities.
function API.predicted_danger_at(pos)
	if not ALB.danger then return 0 end
	return guarded(function() return ALB.danger.predicted_at(pos) end, 0)
end

-- Who holds the ground: positive where friendlies outweigh enemies.
function API.advantage_at(pos)
	if not ALB.danger then return 0 end
	return guarded(function() return ALB.danger.advantage_at(pos) end, 0)
end

-- Ground both sides are on -- contested, as opposed to simply enemy-held.
function API.tension_at(pos)
	if not ALB.danger then return 0 end
	return guarded(function() return ALB.danger.tension_at(pos) end, 0)
end

-- Line of sight, with the caller stating what an unknown answer means. The
-- raycast budget is finite and running out returns unknown, never "clear" -- so
-- the assumption has to be written at the call site.
function API.line_of_sight(a, b, assume_when_unknown)
	if not ALB.danger then return assume_when_unknown and true or false end
	return guarded(function() return ALB.danger.clear(a, b, assume_when_unknown) end,
		assume_when_unknown and true or false) and true or false
end

-- The enemy snapshot Auto Loot Bots already pays to build, offered so a provider
-- does not have to enumerate the world a second time. Keys are strings.
--
-- Auto Loot Bots does not consume this itself. It selects no targets and ranks no
-- enemies -- that is precisely the decision this whole layer exists to delegate.
function API.enemies()
	if not ALB.danger then return {} end
	local list = guarded(function() return ALB.danger.enemies() end, {})
	local out = {}
	for i = 1, #list do
		local e = list[i]
		out[i] = { unit = e.unit, pos = e.pos, kind = e.type and tostring(e.type) or nil,
			key = e.key and tostring(e.key) or nil }
	end
	return out
end

return API
