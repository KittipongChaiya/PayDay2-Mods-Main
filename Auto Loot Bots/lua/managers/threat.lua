-- Auto Loot Bots :: threat-assessment manager (v4)
--
-- The shared danger-sensing layer the combat, stealth and navigation modules read
-- from, so tactical decisions (retreat, avoid a sniper lane, pick a safe cover
-- point, route around a bulldozer) all draw on one consistent picture instead of
-- each re-scanning enemies. It maintains a lightweight danger snapshot each scan:
-- a spatial danger score at any point, an overall combat-intensity level, and the
-- set of active special units.
--
-- Split cleanly into pure scoring (unit-tested headless, no engine) and a thin,
-- feature-detected enemy-enumeration adapter that fails safe: if the game's enemy
-- API isn't present the snapshot is simply empty (danger 0, level "safe"), never
-- an error. Read-only sensing -- it never issues objectives -- so it is on by
-- default (assist-tuned) and cheap (throttled rebuilds).

local ALB = _G.AutoLootBots

ALB.threat = ALB.threat or (ALB.Manager and ALB.Manager.new("threat")) or { name = "threat", enabled = true }
local TH = ALB.threat

TH._snapshot = TH._snapshot or {}   -- list of { pos, type, unit }
TH._intensity = TH._intensity or 0
TH._level = TH._level or "safe"
TH._next = TH._next or 0

local function is_alive(u)
	local a = rawget(_G, "alive")
	if a then return a(u) and true or false end
	return u ~= nil
end

--== pure scoring (headless-testable; opts is explicit for determinism) =======

-- Danger weight of an enemy of tweak-table `ttype`; specials outweigh cops.
function TH.special_weight(ttype, opts)
	opts = opts or {}
	local w = opts.weights
	if w and ttype and w[ttype] then return w[ttype] end
	return opts.default or 1
end

-- Spatial danger at `pos`: each enemy within opts.radius contributes its weight
-- scaled by a linear falloff (full at the point, zero at the radius). Summed.
function TH.point_danger(pos, enemies, opts)
	opts = opts or {}
	local R = opts.radius or 2000
	local total = 0
	for i = 1, #enemies do
		local e = enemies[i]
		local d = mvector3.distance(pos, e.pos)
		if d < R then
			total = total + TH.special_weight(e.type, opts) * (1 - d / R)
		end
	end
	return total
end

-- Overall combat intensity: the summed weight of every live enemy (position-free).
-- Named distinctly from the TH:intensity() accessor so neither shadows the other.
function TH.compute_intensity(enemies, opts)
	local total = 0
	for i = 1, #enemies do total = total + TH.special_weight(enemies[i].type, opts) end
	return total
end

-- Map a numeric score to a level by ascending thresholds { low, medium, high }.
--
-- v5.7: the ladder itself lives in intel/danger.lua, which is the one place that
-- decides what "dangerous" means. This stays as the name the threat layer's own
-- tick and its tests use, so the manager keeps reading as a self-contained unit,
-- but there is only one implementation to get wrong.
function TH.classify(score, th)
	return ALB.danger.classify(score, th)
end

-- The least-dangerous of `points`. Returns the point and its danger score.
function TH.nearest_safe(points, enemies, opts)
	local best, best_d = nil, math.huge
	for i = 1, #points do
		local d = TH.point_danger(points[i], enemies, opts)
		if d < best_d then best_d = d; best = points[i] end
	end
	return best, best_d
end

--== enemy enumeration adapter (feature-detected, guarded) ====================

function TH:_opts()
	local C = ALB.C or {}
	return {
		radius = C.threat_radius or 2000,
		weights = C.threat_special_weights,
		default = C.threat_default_weight or 1,
	}
end

-- The special-unit tweak-table id of a unit (e.g. "tank", "spooc"), or nil.
function TH._unit_type(u)
	local ok, t = pcall(function()
		local b = u.base and u:base()
		return b and b._tweak_table
	end)
	if ok and type(t) == "string" then return t end
	return nil
end

-- Enumerate live enemies as { pos, type, unit }. Returns an empty list when the
-- enemy API is unavailable or errors, so the whole manager degrades to "safe".
function TH:_scan_enemies()
	local out = {}
	local m = rawget(_G, "managers")
	local em = m and m.enemy
	if not em or type(em.all_enemies) ~= "function" then return out end
	local ok, all = pcall(function() return em:all_enemies() end)
	if not ok or type(all) ~= "table" then return out end
	for _, entry in pairs(all) do
		local u = entry and (entry.unit or entry)
		if u and is_alive(u) then
			local ok2, pos = pcall(function() return u.position and u:position() end)
			if ok2 and pos then
				out[#out + 1] = { pos = pos, type = TH._unit_type(u), unit = u }
			end
		end
	end
	return out
end

--== manager lifecycle + queries =============================================

-- Clear the danger picture back to "safe" and publish that, so a disabled or
-- ended threat layer never leaves stale danger data for a consumer to read.
function TH:_reset()
	self._snapshot = {}
	self._intensity = 0
	self._level = "safe"
	self._next = 0
	if ALB.blackboard then
		ALB.blackboard:set("threat_level", "safe")
		ALB.blackboard:set("threat_intensity", 0)
	end
end

function TH:tick(t)
	if not (ALB.settings and ALB.settings.threat_enabled) then
		-- Reset once on the disable transition, then stay a cheap no-op.
		if self._level ~= "safe" or self._intensity ~= 0 then self:_reset() end
		return
	end
	local now = t or 0
	if now < (self._next or 0) then return end
	self._next = now + ((ALB.C and ALB.C.threat_interval) or 0.5)
	self._opts_cache = self:_opts()
	self._snapshot = self:_scan_enemies()
	self._intensity = TH.compute_intensity(self._snapshot, self._opts_cache)
	local prev = self._level
	self._level = TH.classify(self._intensity, (ALB.C and ALB.C.threat_intensity) or {})
	if ALB.blackboard then
		ALB.blackboard:set("threat_level", self._level)
		ALB.blackboard:set("threat_intensity", self._intensity)
	end
	if self._level ~= prev then
		ALB.logger:info(ALB.logger.SUB.threat, nil, "%s", "level " .. tostring(prev) .. " -> " .. self._level ..
			" (intensity " .. self._intensity .. ")")
	end
end

-- Spatial danger at a world position, from the last snapshot.
function TH:danger_at(pos)
	return TH.point_danger(pos, self._snapshot or {}, self._opts_cache or self:_opts())
end

function TH:level() return self._level or "safe" end
function TH:intensity() return self._intensity or 0 end

-- The last enemy snapshot, as a fresh list of { pos, type, unit, key }. Read-only
-- for consumers that need every enemy rather than a danger number -- the v5
-- influence map builds its spatial field from this, and the combat layer reads
-- positions from it. A copy is returned so a consumer iterating it cannot be
-- surprised by the next rebuild, and `key` is resolved here (guarded) so callers
-- never have to touch the engine to identify a unit across scans.
function TH:enemies()
	local out = {}
	for i, e in ipairs(self._snapshot or {}) do
		local key = i
		if e.unit then
			local ok, k = pcall(function() return e.unit:key() end)
			-- tostring, not the raw key: unit keys are userdata in-engine, and a
			-- consumer that used one as a sort key would crash (no `<` operator).
			if ok and k ~= nil then key = tostring(k) end
		end
		out[i] = { pos = e.pos, type = e.type, unit = e.unit, key = key }
	end
	return out
end

-- The active special units in the last snapshot (weight above an ordinary enemy).
function TH:specials()
	local out = {}
	local opts = self._opts_cache or self:_opts()
	local base = opts.default or 1
	for _, e in ipairs(self._snapshot or {}) do
		if TH.special_weight(e.type, opts) > base then out[#out + 1] = e end
	end
	return out
end

-- Whether `pos` is dangerous past a threshold (defaults to the "medium" band).
--
-- v5.7: forwards to the danger authority so the default band is stated once. Kept
-- as a method because it reads naturally at the threat layer and because removing
-- a public accessor buys nothing.
function TH:is_dangerous(pos, threshold)
	return ALB.danger.is_hot(pos, threshold)
end

function TH:on_start() self:_reset() end
function TH:on_stop() self:_reset() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(TH)
end

return TH
