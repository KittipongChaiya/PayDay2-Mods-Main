-- Auto Loot Bots :: influence map (v5 situational awareness)
--
-- v4's threat manager answers "how many enemies are near this point RIGHT NOW".
-- That is enough to react, but not enough to plan: it flickers as units die and
-- spawn, it forgets a firefight the instant the last shooter drops, and it cannot
-- tell you where a Bulldozer will be by the time a bot finishes walking there.
--
-- This layer adds the three things a planner needs on top of that snapshot:
--
--   * MEMORY     -- danger is smoothed toward its new value and decays with a
--                   half-life, so a corridor stays "hot" for a beat after the
--                   shooting stops instead of being declared safe mid-stride.
--   * PREDICTION -- enemies are tracked between scans, so the map can be sampled
--                   at where they are GOING, not only where they were seen.
--   * SIDES      -- a friendly layer alongside the hostile one, so "contested"
--                   (both sides present) is distinguishable from "enemy-held",
--                   which are very different answers to "is this route safe".
--
-- STRUCTURE. Sources are aggregated into a coarse spatial hash (one bucket per
-- `influence_cell`), and falloff is applied when the map is SAMPLED rather than
-- when it is built. Stamping is then O(enemies) instead of O(enemies x cells in
-- radius), which in 3D is the difference between cheap and unaffordable. Sampling
-- walks the field, which is why the field is hard-bounded to `influence_max_cells`
-- -- the heaviest cells are kept and the rest dropped, so both cost and memory
-- stay flat on a long heist.
--
-- NO mvector3 ANYWHERE. Every helper reads `.x/.y/.z` and does its own component
-- arithmetic, exactly as combat.lua's centroid does. The native bindings require
-- Vector3 userdata and access-violate on a plain table; by never calling them this
-- module works identically on engine positions and on the plain tables the
-- headless tests use, and cannot crash on either.
--
-- Read-only sensing: it issues no objective and mutates no game state, so it is
-- on by default.

local ALB = _G.AutoLootBots

ALB.influence = ALB.influence or (ALB.Manager and ALB.Manager.new("influence"))
	or { name = "influence", enabled = true }
local INF = ALB.influence

INF._hostile = INF._hostile or {}    -- cell key -> { w, n, x, y, z }
INF._friendly = INF._friendly or {}
INF._predicted = INF._predicted or {}
INF._tracks = INF._tracks or {}      -- source key -> { x, y, z, vx, vy, vz }
INF._next = INF._next or 0
INF._last = nil                      -- time of the last rebuild, for dt

--============================================================================
-- pure core (headless-testable; no engine access below this banner)
--============================================================================

-- Bucket a position into a grid cell. `math.floor` (not truncation) is what makes
-- negative coordinates bucket correctly -- truncating would fold -100 and +100
-- into the same cell either side of the origin.
function INF.cell_key(x, y, z, size)
	return math.floor((x or 0) / size) .. "_" ..
		math.floor((y or 0) / size) .. "_" ..
		math.floor((z or 0) / size)
end

local function distance(ax, ay, az, bx, by, bz)
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Aggregate weighted point sources into a spatial hash. Each cell carries the
-- summed weight, the contributing count, and the MEAN position of its sources --
-- the mean rather than the cell centre, so a sample near the edge of a big cell
-- is not pulled toward a place nothing actually is.
function INF.stamp(sources, size)
	local field = {}
	for i = 1, #sources do
		local s = sources[i]
		local x, y, z = s.x or 0, s.y or 0, s.z or 0
		local key = INF.cell_key(x, y, z, size)
		local c = field[key]
		if not c then
			field[key] = { w = s.weight or 1, n = 1, x = x, y = y, z = z }
		else
			-- Running mean, so a cell's position never depends on arrival order.
			local n = c.n + 1
			c.x = c.x + (x - c.x) / n
			c.y = c.y + (y - c.y) / n
			c.z = c.z + (z - c.z) / n
			c.n = n
			c.w = c.w + (s.weight or 1)
		end
	end
	return field
end

-- Danger at a point: every cell within `radius` contributes its weight scaled by
-- a linear falloff, matching threat.point_danger so the two layers are directly
-- comparable and a reader does not have to learn a second scale.
function INF.sample(field, pos, opts)
	opts = opts or {}
	local R = opts.radius or 2000
	local px, py, pz = pos.x or 0, pos.y or 0, pos.z or 0
	local total = 0
	for _, c in pairs(field) do
		local d = distance(px, py, pz, c.x, c.y, c.z)
		if d < R then total = total + c.w * (1 - d / R) end
	end
	return total
end

-- Exponential smoothing toward `cur`. A cell seen for the FIRST time is adopted
-- at full value rather than eased in: a threat appearing must register now, while
-- a threat leaving is what we want to be sceptical about.
local function smooth(prev, cur, alpha)
	if prev == nil then return cur end
	return prev + alpha * (cur - prev)
end

-- Half-life decay for a cell nothing reported this round.
local function decay(value, dt, half_life)
	if dt <= 0 or half_life <= 0 then return value end
	return value * 0.5 ^ (dt / half_life)
end

-- Keep only the `max` heaviest cells. Sorting is on the NUMERIC weight and the
-- string cell key -- never on anything engine-owned -- so this is safe in-game.
local function bound(field, max)
	local keys = {}
	for k in pairs(field) do keys[#keys + 1] = k end
	if #keys <= max then return field end
	table.sort(keys, function(a, b)
		local wa, wb = field[a].w, field[b].w
		if wa == wb then return a < b end     -- stable tie-break on the string key
		return wa > wb
	end)
	local out = {}
	for i = 1, max do out[keys[i]] = field[keys[i]] end
	return out
end

-- Merge this round's observations into the previous field: cells seen now are
-- smoothed toward their new value, cells not seen decay, and cells that have
-- faded below `epsilon` are dropped so the map cannot accumulate dead ground.
function INF.blend(prev, cur, opts)
	opts = opts or {}
	local alpha = opts.alpha or 0.35
	local dt = opts.dt or 0
	local half_life = opts.half_life or 4
	local epsilon = opts.epsilon or 0.05
	local out = {}

	for key, c in pairs(cur) do
		local was = prev[key]
		out[key] = {
			w = smooth(was and was.w or nil, c.w, alpha),
			n = c.n, x = c.x, y = c.y, z = c.z,
		}
	end
	for key, c in pairs(prev) do
		if not cur[key] then
			local w = decay(c.w, dt, half_life)
			if w > epsilon then
				out[key] = { w = w, n = 0, x = c.x, y = c.y, z = c.z }
			end
		end
	end
	return bound(out, opts.max_cells or 256)
end

-- Update per-source velocity from consecutive observations. Sources absent this
-- round are forgotten outright: a remembered ghost would keep predicting motion
-- for a unit that no longer exists.
function INF.update_tracks(tracks, sources, dt)
	local out = {}
	-- A dt of zero would divide by zero; an absurd one is a pause or a level load,
	-- where the position delta says nothing about how fast anything is moving.
	local usable = dt and dt > 0 and dt <= 5
	for i = 1, #sources do
		local s = sources[i]
		local key = s.key or i
		local x, y, z = s.x or 0, s.y or 0, s.z or 0
		local was = tracks[key]
		if was and usable then
			out[key] = {
				x = x, y = y, z = z,
				vx = (x - was.x) / dt,
				vy = (y - was.y) / dt,
				vz = (z - was.z) / dt,
			}
		else
			out[key] = { x = x, y = y, z = z, vx = 0, vy = 0, vz = 0 }
		end
	end
	return out
end

-- Project each source forward along its tracked velocity. An untracked source
-- (first sighting) stays put -- guessing a direction for it would be invention.
function INF.predict(sources, tracks, horizon)
	local out = {}
	for i = 1, #sources do
		local s = sources[i]
		local tr = tracks[s.key or i]
		if tr then
			out[i] = {
				x = (s.x or 0) + tr.vx * horizon,
				y = (s.y or 0) + tr.vy * horizon,
				z = (s.z or 0) + tr.vz * horizon,
				weight = s.weight, key = s.key,
			}
		else
			out[i] = s
		end
	end
	return out
end

-- Ground both sides are on. The minimum, not the sum: a place with ten enemies
-- and no friendlies is dangerous, not contested.
function INF.contested(hostile, friendly, pos, opts)
	return math.min(INF.sample(hostile, pos, opts), INF.sample(friendly, pos, opts))
end

-- Who holds the ground: positive where friendlies outweigh enemies.
function INF.advantage(hostile, friendly, pos, opts)
	return INF.sample(friendly, pos, opts) - INF.sample(hostile, pos, opts)
end

--============================================================================
-- manager (gathering is guarded; a sensing failure yields an empty map)
--============================================================================

function INF:_opts()
	local C = ALB.C or {}
	return {
		size = C.influence_cell or 500,
		radius = C.influence_radius or 2000,
		alpha = C.influence_alpha or 0.35,
		half_life = C.influence_half_life or 4.0,
		epsilon = C.influence_epsilon or 0.05,
		max_cells = C.influence_max_cells or 256,
		horizon = C.influence_horizon or 1.0,
	}
end

-- Hostile sources from the shared threat snapshot, weighted exactly as the threat
-- manager weights them so the two layers agree about what a Bulldozer is worth.
function INF:_hostile_sources()
	local TH = ALB.threat
	if not TH or type(TH.enemies) ~= "function" then return {} end
	local ok, list = pcall(function() return TH:enemies() end)
	if not ok or type(list) ~= "table" then return {} end
	local weight_of = TH.special_weight
	local wopts = { weights = (ALB.C or {}).threat_special_weights,
		default = (ALB.C or {}).threat_default_weight or 1 }
	local out = {}
	for i = 1, #list do
		local e = list[i]
		local p = e and e.pos
		if p then
			out[#out + 1] = {
				x = p.x, y = p.y, z = p.z, key = e.key or i,
				weight = weight_of and weight_of(e.type, wopts) or 1,
			}
		end
	end
	return out
end

-- Friendly sources: the live crew, from the world model's roster when it is
-- available. Every ally counts the same -- this layer answers "are we here", not
-- "how good are we".
function INF:_friendly_sources()
	local snap = ALB.world_model and ALB.world_model:snapshot()
	local allies = snap and snap.team and snap.team.allies
	if type(allies) ~= "table" then return {} end
	local out = {}
	for i = 1, #allies do
		local ok, p = pcall(function() return allies[i]:position() end)
		if ok and p then
			out[#out + 1] = { x = p.x, y = p.y, z = p.z, weight = 1, key = "ally" .. i }
		end
	end
	return out
end

function INF:_clear()
	self._hostile, self._friendly, self._predicted, self._tracks = {}, {}, {}, {}
	self._next, self._last = 0, nil
	if ALB.blackboard then ALB.blackboard:clear("influence") end
end

function INF:tick(t)
	if not (ALB.settings and ALB.settings.influence_map) then
		if self._last ~= nil then self:_clear() end
		return
	end
	local now = t or 0
	if now < (self._next or 0) then return end
	local interval = (ALB.C and ALB.C.influence_interval) or 0.5
	self._next = now + interval
	local dt = self._last and (now - self._last) or 0
	self._last = now

	local opts = self:_opts()
	self._opts_cache = opts

	local hostile = self:_hostile_sources()
	self._tracks = INF.update_tracks(self._tracks, hostile, dt)

	self._hostile = INF.blend(self._hostile, INF.stamp(hostile, opts.size),
		{ alpha = opts.alpha, dt = dt, half_life = opts.half_life,
		  epsilon = opts.epsilon, max_cells = opts.max_cells })
	self._friendly = INF.blend(self._friendly,
		INF.stamp(self:_friendly_sources(), opts.size),
		{ alpha = opts.alpha, dt = dt, half_life = opts.half_life,
		  epsilon = opts.epsilon, max_cells = opts.max_cells })
	-- The predicted layer is deliberately NOT blended: it is a projection of this
	-- instant, not an accumulated history, and smoothing it would smear the very
	-- lead time it exists to provide.
	self._predicted = INF.stamp(INF.predict(hostile, self._tracks, opts.horizon), opts.size)

	if ALB.blackboard then
		ALB.blackboard:set("influence", {
			t = now, hostile = self._hostile, friendly = self._friendly,
			predicted = self._predicted,
		})
	end
end

--== queries =================================================================

function INF:_q() return self._opts_cache or self:_opts() end

function INF:danger_at(pos) return INF.sample(self._hostile, pos, self:_q()) end
function INF:predicted_danger_at(pos) return INF.sample(self._predicted, pos, self:_q()) end
function INF:friendly_at(pos) return INF.sample(self._friendly, pos, self:_q()) end

function INF:tension_at(pos)
	return INF.contested(self._hostile, self._friendly, pos, self:_q())
end

function INF:advantage_at(pos)
	return INF.advantage(self._hostile, self._friendly, pos, self:_q())
end

-- Cell counts, for the diagnostics dump and the performance budget test.
function INF:size()
	local h, f = 0, 0
	for _ in pairs(self._hostile) do h = h + 1 end
	for _ in pairs(self._friendly) do f = f + 1 end
	return h, f
end

function INF:on_start() self:_clear() end
function INF:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(INF)
end

return INF
