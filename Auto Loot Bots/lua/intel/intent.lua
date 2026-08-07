-- Auto Loot Bots :: intent prediction (v5 situational awareness)
--
-- The mod's headline promise since v1 is that it takes NO player commands. That
-- is only pleasant to play with if the bots can work out what the crew is doing
-- on their own -- otherwise "no commands" just means "no cooperation". This layer
-- is where that inference lives: each scan it reads what every player is
-- observably doing and names the goal that best explains it.
--
-- HONESTY ABOUT WHAT THIS IS. PAYDAY 2 exposes no player intent, and there is no
-- way to ask. Everything here is a heuristic read of observable state, so every
-- prediction carries a confidence and the two tiers are meaningfully different:
--
--   0.9 (confident) -- directly observed. Carrying a bag IS securing loot.
--   0.6 (inferred)  -- deduced from circumstance. Standing in a dangerous place
--                      probably means fighting, but it might mean being lost.
--
-- Consumers must weight by confidence rather than treating a prediction as fact.
--
-- RULE ORDER matters and is deliberate: a person is doing one thing at a time, so
-- the rules are tried strongest-evidence-first and the first match wins. Carrying
-- outranks everything because it is the only state that cannot be misread.
--
-- THE VECTOR3 CONTRACT. Speed comes from comparing this scan's position with the
-- last one, which means positions are STORED across scans. They are stored as
-- real Vector3 copies via mvector3.copy: the native bindings require userdata and
-- access-violate on a plain {x,y,z} table, and storing a bare table here would
-- crash the game on the following scan rather than at the point of the mistake.
--
-- Read-only sensing: it predicts and publishes, it never acts. On by default.

local ALB = _G.AutoLootBots

ALB.intent = ALB.intent or (ALB.Manager and ALB.Manager.new("intent"))
	or { name = "intent", enabled = true }
local INT = ALB.intent

INT._pred = INT._pred or {}          -- player key -> { intent, confidence, pos }
INT._last_pos = INT._last_pos or {}  -- player key -> Vector3 (a COPY; see header)
INT._last_t = INT._last_t or nil

-- The goals a player can be read as pursuing. Kept as a named set so consumers
-- compare against a constant rather than a spelled-out string.
INT.GOAL = {
	SECURE_LOOT = "secure_loot",
	REVIVE = "revive",
	COMBAT = "combat",
	ADVANCE = "advance",
	IDLE = "idle",
}

--============================================================================
-- pure core (headless-testable; no engine access below this banner)
--============================================================================

-- Speed in units/second between two observations. Returns 0 rather than a wild
-- number for the cases where the delta says nothing: a first sighting, a zero dt,
-- or a gap so large it is a pause or a level load rather than movement.
function INT.compute_speed(prev, cur, dt)
	if not prev or not cur then return 0 end
	if not dt or dt <= 0 or dt > 5 then return 0 end
	return mvector3.distance(prev, cur) / dt
end

-- Who is presumably going to revive whom.
--
-- Each downed ally is matched to the nearest crew member within `range`, nearest
-- casualty first, and an actor already committed is not matched again -- one
-- person cannot revive two people at once, and predicting that they will would
-- have bots stand back waiting for a rescue that is not coming.
--
-- Returns { [actor.key] = index of the downed they are presumed to be going to }.
function INT.assign_revives(actors, downed, range)
	local out = {}
	if #actors == 0 or #downed == 0 then return out end
	range = range or 2500

	-- Order the casualties by how close help is, so the most obviously-attended
	-- one claims its reviver first. Sorting is on a NUMBER computed here, never on
	-- an engine value.
	local order = {}
	for i = 1, #downed do
		local best = math.huge
		for j = 1, #actors do
			local d = mvector3.distance(downed[i].pos, actors[j].pos)
			if d < best then best = d end
		end
		order[#order + 1] = { i = i, d = best }
	end
	table.sort(order, function(a, b)
		if a.d == b.d then return a.i < b.i end   -- stable: index breaks the tie
		return a.d < b.d
	end)

	local taken = {}
	for _, entry in ipairs(order) do
		local target = downed[entry.i]
		local best_key, best_d = nil, math.huge
		for j = 1, #actors do
			local a = actors[j]
			if not taken[a.key] then
				local d = mvector3.distance(target.pos, a.pos)
				if d <= range and d < best_d then
					best_d, best_key = d, a.key
				end
			end
		end
		if best_key then
			taken[best_key] = true
			out[best_key] = entry.i
		end
	end
	return out
end

-- Name the goal that best explains `state`. First match wins; see the header for
-- why the order is what it is.
--
-- state = { carrying, reviving, danger, speed }
function INT.predict(state, opts)
	opts = opts or {}
	local confident = opts.confident or 0.9
	local inferred = opts.inferred or 0.6

	if state.carrying then
		return { intent = INT.GOAL.SECURE_LOOT, confidence = confident }
	end
	if state.reviving then
		-- Inferred, not observed: we deduced this from proximity, and a player
		-- standing near a downed teammate may simply be shooting over them.
		return { intent = INT.GOAL.REVIVE, confidence = inferred, target = state.revive_target }
	end
	if (state.danger or 0) >= (opts.combat_danger or 1.5) then
		return { intent = INT.GOAL.COMBAT, confidence = inferred }
	end
	if (state.speed or 0) >= (opts.advance_speed or 150) then
		return { intent = INT.GOAL.ADVANCE, confidence = inferred }
	end
	return { intent = INT.GOAL.IDLE, confidence = inferred }
end

--============================================================================
-- manager (every engine read guarded; one bad unit never aborts the scan)
--============================================================================

function INT:_opts()
	local C = ALB.C or {}
	return {
		combat_danger = C.intent_combat_danger or 1.5,
		advance_speed = C.intent_advance_speed or 150,
		revive_range = C.intent_revive_range or 2500,
		confident = C.intent_confident or 0.9,
		inferred = C.intent_inferred or 0.6,
	}
end

-- Resolve a unit's identity as a STRING. Unit keys are userdata in-engine; a
-- string projection is safe to use as a table key, to sort, and to log.
local function key_of(unit)
	local ok, k = pcall(function() return unit:key() end)
	if ok and k ~= nil then return tostring(k) end
	return nil
end

local function position_of(unit)
	local ok, p = pcall(function() return unit:position() end)
	if ok and p then return p end
	return nil
end

-- Reduce the roster to the actors we can actually reason about: those with both a
-- resolvable key and a position. A unit that fails either is skipped rather than
-- allowed to abort the pass.
function INT:_actors(players)
	local out = {}
	for i = 1, #players do
		local u = players[i]
		local k = u and key_of(u)
		local p = k and position_of(u)
		if k and p then out[#out + 1] = { key = k, pos = p, unit = u } end
	end
	return out
end

function INT:_downed_actors(downed)
	local out = {}
	for i = 1, #downed do
		local p = downed[i] and position_of(downed[i])
		if p then out[#out + 1] = { pos = p, unit = downed[i] } end
	end
	return out
end

function INT:_danger_at(pos)
	-- The SUSTAINED reading: the influence map has memory, so a player who just
	-- walked out of a firefight still reads as fighting. v5.7 moved the map
	-- selection and its fallback into intel/danger.lua -- this module used to carry
	-- its own copy of that chain, which is how two subsystems could disagree about
	-- how dangerous the same point was in the same scan.
	if not ALB.danger then return 0 end
	local ok, d = pcall(function() return ALB.danger.sustained_at(pos) end)
	return (ok and type(d) == "number") and d or 0
end

local function is_carrying(unit)
	if not (ALB.bots and ALB.bots.is_carrying) then return false end
	local ok, res = pcall(ALB.bots.is_carrying, unit)
	return (ok and res) and true or false
end

function INT:_clear()
	self._pred = {}
	self._last_pos = {}
	self._last_t = nil
	if ALB.blackboard then ALB.blackboard:clear("predicted_intent") end
end

function INT:tick(t)
	if not (ALB.settings and ALB.settings.intent_prediction) then
		if next(self._pred) or self._last_t then self:_clear() end
		return
	end
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if not (snap and snap.in_heist) then
		if next(self._pred) then self:_clear() end
		return
	end

	local now = t or 0
	local dt = self._last_t and (now - self._last_t) or 0
	self._last_t = now
	local opts = self:_opts()

	local actors = self:_actors(snap.team.players or {})
	local downed = self:_downed_actors(snap.team.downed or {})
	local revivers = INT.assign_revives(actors, downed, opts.revive_range)

	local pred, seen = {}, {}
	for _, a in ipairs(actors) do
		seen[a.key] = true
		local speed = INT.compute_speed(self._last_pos[a.key], a.pos, dt)
		local p = INT.predict({
			carrying = is_carrying(a.unit),
			reviving = revivers[a.key] ~= nil,
			revive_target = revivers[a.key] and downed[revivers[a.key]].unit or nil,
			danger = self:_danger_at(a.pos),
			speed = speed,
		}, opts)
		p.pos = a.pos
		p.speed = speed
		pred[a.key] = p
		-- A COPY, not the engine's own vector: the unit will move, and holding its
		-- live position would compare this scan against itself next scan.
		self._last_pos[a.key] = mvector3.copy(a.pos)
	end

	-- Forget anyone no longer on the roster, so a player who left cannot keep a
	-- prediction (or a tracked position) alive for the rest of the heist.
	for k in pairs(self._last_pos) do
		if not seen[k] then self._last_pos[k] = nil end
	end

	self._pred = pred
	if ALB.blackboard then ALB.blackboard:set("predicted_intent", pred) end
end

--== queries =================================================================

-- The prediction for a player key, or nil if there is none. Consumers should read
-- `.confidence` as well as `.intent` -- see the header.
function INT:of(key) return self._pred[key] end

function INT:all() return self._pred end

-- Everyone currently read as pursuing `goal`, as a list of keys.
function INT:pursuing(goal)
	local out = {}
	for k, p in pairs(self._pred) do
		if p.intent == goal then out[#out + 1] = k end
	end
	return out
end

function INT:on_start() self:_clear() end
function INT:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(INT)
end

return INT
