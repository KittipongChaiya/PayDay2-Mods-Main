-- Auto Loot Bots :: mission analysis manager (v3)
--
-- Wraps the v2 destination discovery (destinations.lua, untouched) and adds the
-- "read the mission" intelligence the loot brain needs:
--   * classification  -- label each drop-off (loot zone / vehicle:van|boat|heli /
--                        zipline) and mark whether it MOVES, so later phases can
--                        stage and route around moving escapes.
--   * escape state    -- whether a mobile escape/transport secure point (vehicle
--                        or zipline) is currently in play, distinct from static
--                        loot zones; emitted as "escape_changed" when it flips.
--   * change events    -- "destinations_changed" when the drop-off set changes,
--                        so other subsystems react instead of re-scanning.
--   * cheap caching    -- a static (no moving transport) drop-off set is trusted
--                        for a short TTL and skipped between the events that could
--                        change it (alarm, secure, objective), eliminating a full
--                        mission re-enumeration on every scan. Maps with a moving
--                        escape always refresh, so correctness is preserved.
--
-- Everything here is generic: it reads the live mission scripts, vehicles and
-- ziplines via the v2 primitives, with no per-map coordinates. Transport labels
-- are best-effort and never gate behaviour -- they inform staging, debug and
-- stats. Fully driven by the controller's discover phase (ordering guarantees the
-- scheduler sees this scan's result); the registry provides its lifecycle.

local ALB = _G.AutoLootBots

ALB.mission_analysis = ALB.mission_analysis or ALB.Manager.new("mission_analysis")
local MA = ALB.mission_analysis

MA._dests = MA._dests or {}
MA._escape = MA._escape or { available = false, kinds = {} }
MA._dirty = true                 -- force a full enumeration on the first discover
MA._last_full = -math.huge       -- game time of the last full enumeration
MA._last_keys = MA._last_keys or {}

local function now_time()
	return TimerManager:game():time()
end

--============================================================================
-- classification (pure -- unit tested)
--============================================================================

-- Best-effort readable label for a loot-securing vehicle. Never gates behaviour;
-- used for staging hints, debug and stats. Falls back to "vehicle".
function MA._vehicle_label(unit)
	local is_alive = (ALB.util and ALB.util.is_alive) or function(u) return u ~= nil end
	if not is_alive(unit) then return "vehicle" end
	local vd = unit.vehicle_driving and unit:vehicle_driving()
	local tw = vd and vd._tweak_data
	local name = tw and (tw.name or tw.name_id)
	if type(name) == "string" then
		local n = name:lower()
		if n:find("boat") then return "boat" end
		if n:find("heli") then return "helicopter" end
		if n:find("plane") then return "plane" end
		if n:find("truck") then return "truck" end
		if n:find("train") then return "train" end
	end
	return "vehicle"
end

-- Annotate a raw destination (from destinations.find_all) with transport label,
-- whether it moves, and whether it is a securing point. Returns the same table.
function MA.classify(dest)
	if dest.kind == "vehicle" then
		dest.transport = MA._vehicle_label(dest.unit)
		dest.moving = true
	elseif dest.kind == "zipline" then
		dest.transport = "zipline"
		dest.moving = false
	else -- "area" -- a static loot-securing zone/trigger
		dest.transport = "loot_zone"
		dest.moving = false
	end
	dest.is_secure_point = true
	return dest
end

-- A "mobile escape/transport" secure point (vehicle or zipline) is meaningfully
-- different from a static loot zone: its presence means the crew can actually
-- leave with the loot. Returns { available, kinds = { <transport> = true } }.
function MA.compute_escape(list)
	local kinds, available = {}, false
	for _, d in ipairs(list) do
		if d.kind == "vehicle" or d.kind == "zipline" then
			available = true
			kinds[d.transport or d.kind] = true
		end
	end
	return { available = available, kinds = kinds }
end

-- Stable identity key for change detection. Prefers an explicit key, then a unit
-- key, then a mission-element id, then a coarse position bucket. All guarded.
function MA._dest_key(d)
	if d.key ~= nil then return tostring(d.key) end
	if d.unit and d.unit.key then
		local ok, k = pcall(function() return d.unit:key() end)
		if ok and k then return d.kind .. ":u" .. tostring(k) end
	end
	if d.element then
		local ok, id = pcall(function() return d.element.id and d.element:id() end)
		if ok and id then return d.kind .. ":e" .. tostring(id) end
	end
	local p = d.pos or (d.nav and d.nav.pos)
	if p then
		return d.kind .. ":p" .. math.floor(p.x / 50) .. "_" .. math.floor(p.y / 50) .. "_" .. math.floor(p.z / 50)
	end
	return tostring(d.kind) .. ":?"
end

function MA._keys_of(list)
	local set = {}
	for _, d in ipairs(list) do set[MA._dest_key(d)] = true end
	return set
end

function MA._sets_differ(a, b)
	for k in pairs(a) do if not b[k] then return true end end
	for k in pairs(b) do if not a[k] then return true end end
	return false
end

--============================================================================
-- discovery
--============================================================================

function MA:_has_moving()
	for _, d in ipairs(self._dests) do
		if d.moving then return true end
	end
	return false
end

-- Re-read the live mission, classify, and detect state changes.
function MA:_full_rescan(now)
	local raw = ALB.destinations.find_all() or {}
	for _, d in ipairs(raw) do MA.classify(d) end
	self._dests = raw
	self._dirty = false
	self._last_full = now
	self:_detect_changes()
end

function MA:_detect_changes()
	local esc = MA.compute_escape(self._dests)
	if esc.available ~= self._escape.available then
		if ALB.events then ALB.events:emit("escape_changed", { available = esc.available, kinds = esc.kinds }) end
		ALB.logger:info(ALB.logger.SUB.mission, nil, "escape %s",
			esc.available and "available" or "gone")
	end
	self._escape = esc

	local keys = MA._keys_of(self._dests)
	if MA._sets_differ(self._last_keys, keys) then
		self._last_keys = keys
		if ALB.events then ALB.events:emit("destinations_changed", { count = #self._dests }) end
		ALB.logger:info(ALB.logger.SUB.mission, nil, "drop-off set changed: %d secure point(s)", #self._dests)
	end
end

-- Controller discover phase entry point. Returns the current classified drop-off
-- list, doing a full re-enumeration only when needed: on the first scan, when a
-- relevant event marked us dirty, when any drop-off moves (so positions stay
-- live), or when the static-trust TTL has elapsed.
function MA:discover(now)
	now = now or now_time()
	local need_full = self._dirty or (#self._dests == 0)
	if not need_full then
		if self:_has_moving() then
			need_full = true
		elseif (now - self._last_full) >= (ALB.C.mission_static_ttl or 2.0) then
			need_full = true
		end
	end
	if need_full then
		self:_full_rescan(now)
	end
	return self._dests
end

-- Current classified drop-off list (last discovered).
function MA:current()
	return self._dests
end

-- { available, kinds } escape/transport state.
function MA:escape_state()
	return self._escape
end

function MA:mark_dirty()
	self._dirty = true
end

--============================================================================
-- lifecycle
--============================================================================

function MA:on_start()
	self._dirty = true
	self._last_full = -math.huge
	self._dests = {}
	self._last_keys = {}
	self._escape = { available = false, kinds = {} }
	local E = ALB.events
	if E then
		local function mark() MA:mark_dirty() end
		E:subscribe("alarm_state_changed", "mission_analysis", mark)
		E:subscribe("bag_secured", "mission_analysis", mark)
		E:subscribe("objective_changed", "mission_analysis", mark)
	end
end

function MA:on_stop()
	local E = ALB.events
	if E then
		E:unsubscribe("alarm_state_changed", "mission_analysis")
		E:unsubscribe("bag_secured", "mission_analysis")
		E:unsubscribe("objective_changed", "mission_analysis")
	end
end

if ALB.registry then ALB.registry:register(MA) end
