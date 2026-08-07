-- Auto Loot Bots :: manager registry (v3 core)
--
-- Holds the ordered set of managers and broadcasts lifecycle calls to them.
-- Registration order is preserved and used as drive order, so managers can be
-- registered in dependency order (mission analysis before scheduling, etc.).
--
-- Every per-manager call is guarded: one manager throwing can never stop the
-- others or break the controller tick. tick() is profiled per manager (under the
-- "mgr:<name>" label) when the profiler is enabled, giving the "profile every
-- subsystem" visibility the design calls for at zero cost when it is off.
--
-- This is the clean extension point: any module (including third-party add-ons)
-- can build a table with a `name` plus any lifecycle methods and register it.

local ALB = _G.AutoLootBots

ALB.registry = ALB.registry or {}
local R = ALB.registry

R._list = R._list or {}      -- managers in registration order
R._byname = R._byname or {}  -- name -> manager

-- Call m:method(...) if it exists, guarded. Errors are logged (debug) and
-- swallowed so a faulty manager degrades gracefully instead of breaking the tick.
local function call(m, method, a, b)
	local fn = m[method]
	if type(fn) ~= "function" then return end
	local ok, err = pcall(fn, m, a, b)
	if not ok then
		-- v4.1: a manager that throws is degrading silently -- the tick continues
		-- without it. That is a real defect, so it is reported at WARN under the
		-- `registry` subsystem rather than whispered at DEBUG where nobody looks.
		local L = ALB.logger
		if L and L.warn then
			L:warn(L.SUB.registry, nil, "manager '%s':%s failed: %s",
				tostring(m.name), method, tostring(err))
		elseif ALB.log then
			ALB.log:c("registry", "manager '" .. tostring(m.name) .. "':" .. method ..
				" failed: " .. tostring(err))
		end
	end
end

-- Register a manager (idempotent by name). Returns the registered manager (the
-- existing one if the name was already taken). init() runs immediately.
function R:register(m)
	assert(type(m) == "table" and type(m.name) == "string" and m.name ~= "",
		"registry:register expects a table with a non-empty name")
	local existing = self._byname[m.name]
	if existing then return existing end
	self._list[#self._list + 1] = m
	self._byname[m.name] = m
	call(m, "init")
	return m
end

function R:get(name) return self._byname[name] end
function R:all() return self._list end
function R:count() return #self._list end

local function is_active(m)
	return m.enabled ~= false
end

function R:start()
	for _, m in ipairs(self._list) do
		if is_active(m) then call(m, "on_start") end
	end
end

function R:stop()
	for _, m in ipairs(self._list) do call(m, "on_stop") end
end

function R:reset()
	for _, m in ipairs(self._list) do call(m, "on_reset") end
end

-- Throttled scan tick. Profiled per manager when the profiler is on; the timing
-- closure is only allocated in that case.
function R:tick(t, dt)
	local prof = ALB.profiler
	local profiled = prof and prof.measure and ALB.settings and ALB.settings.enable_profiler
	for _, m in ipairs(self._list) do
		if is_active(m) then
			if profiled then
				prof:measure("mgr:" .. m.name, function() call(m, "tick", t, dt) end)
			else
				call(m, "tick", t, dt)
			end
		end
	end
end

-- Every-frame pass for managers that need it (kept cheap by convention).
function R:frame(t, dt)
	for _, m in ipairs(self._list) do
		if is_active(m) then call(m, "frame", t, dt) end
	end
end

function R:debug_draw()
	for _, m in ipairs(self._list) do
		if is_active(m) then call(m, "debug_draw") end
	end
end

-- Full teardown, used by tests to get a clean registry.
function R:clear()
	self._list = {}
	self._byname = {}
end
