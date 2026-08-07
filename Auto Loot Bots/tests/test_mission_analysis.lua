-- Auto Loot Bots :: unit tests for the mission analysis manager

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/events.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")
mock.load("config.lua")
mock.load("sensors.lua") -- provides ALB.util used by classification

local ALB = _G.AutoLootBots

-- Inject a controllable destination source in place of the real (engine-backed)
-- destinations.find_all, and count how often it is called.
local FIND_CALLS = 0
local FIXTURE = {}
ALB.destinations = {
	find_all = function()
		FIND_CALLS = FIND_CALLS + 1
		return FIXTURE
	end,
}

mock.load("managers/mission_analysis.lua")
local MA = ALB.mission_analysis

local function area(key) return { kind = "area", key = key or "area1", pos = _G.Vector3(0, 0, 0), nav = { nav_seg = 1 } } end
local function zipline(key) return { kind = "zipline", key = key or "zip1", pos = _G.Vector3(1, 0, 0), nav = { nav_seg = 2 } } end
local function vehicle(key, name)
	local unit = { _alive = true, vehicle_driving = function() return { _tweak_data = { name = name or "escape_van" } } end }
	function unit:key() return key or "veh1" end
	return { kind = "vehicle", key = key or "veh1", unit = unit, pos = _G.Vector3(2, 0, 0), nav = { nav_seg = 3 } }
end

-- Reset MA to a clean discovery state between tests.
local function reset(fixture)
	FIXTURE = fixture or {}
	FIND_CALLS = 0
	MA._dirty = true
	MA._last_full = -math.huge
	MA._dests = {}
	MA._last_keys = {}
	MA._escape = { available = false, kinds = {} }
end

T.test("classify labels area / zipline / vehicle and marks movement", function()
	local a = MA.classify(area())
	T.eq(a.transport, "loot_zone")
	T.falsy(a.moving)
	local z = MA.classify(zipline())
	T.eq(z.transport, "zipline")
	T.falsy(z.moving)
	local v = MA.classify(vehicle("v", "police_boat"))
	T.eq(v.transport, "boat")
	T.truthy(v.moving)
end)

T.test("compute_escape: false for loot zones, true when a transport exists", function()
	T.falsy(MA.compute_escape({ MA.classify(area()) }).available)
	local esc = MA.compute_escape({ MA.classify(area()), MA.classify(vehicle()) })
	T.truthy(esc.available)
	T.truthy(esc.kinds.vehicle)
end)

T.test("discover returns the classified drop-off list", function()
	reset({ area(), zipline() })
	local list = MA:discover(0)
	T.eq(#list, 2)
	T.eq(list[1].transport, "loot_zone")
	T.eq(list[2].transport, "zipline")
end)

T.test("discover emits destinations_changed when the set changes", function()
	reset({ area("a1") })
	local fired = 0
	ALB.events:subscribe("destinations_changed", "t", function() fired = fired + 1 end)
	MA:discover(0)              -- a1 appears
	T.eq(fired, 1)
	MA._dirty = true
	FIXTURE = { area("a1"), area("a2") }
	MA:discover(0.1)            -- a2 added
	T.eq(fired, 2)
	ALB.events:unsubscribe("destinations_changed", "t")
end)

T.test("discover emits escape_changed only on transitions", function()
	reset({ area() })
	local fired = 0
	ALB.events:subscribe("escape_changed", "t", function() fired = fired + 1 end)
	MA:discover(0)              -- no escape
	T.eq(fired, 0)
	MA._dirty = true
	FIXTURE = { area(), vehicle() }
	MA:discover(0.1)           -- escape appears
	T.eq(fired, 1)
	T.truthy(MA:escape_state().available)
	ALB.events:unsubscribe("escape_changed", "t")
end)

T.test("a static, clean drop-off set is cached (no re-enumeration) within TTL", function()
	reset({ area() })
	MA:discover(0)             -- full: FIND_CALLS = 1
	T.eq(FIND_CALLS, 1)
	MA:discover(0.5)           -- within TTL, static, clean -> skip
	MA:discover(1.0)
	T.eq(FIND_CALLS, 1)
	MA:discover(2.5)           -- TTL elapsed -> refresh
	T.eq(FIND_CALLS, 2)
end)

T.test("mark_dirty forces a re-enumeration within TTL", function()
	reset({ area() })
	MA:discover(0)
	T.eq(FIND_CALLS, 1)
	MA:mark_dirty()
	MA:discover(0.1)
	T.eq(FIND_CALLS, 2)
end)

T.test("a moving drop-off is always refreshed (positions stay live)", function()
	reset({ vehicle() })
	MA:discover(0)
	MA:discover(0.1)
	MA:discover(0.2)
	T.eq(FIND_CALLS, 3)        -- every scan, because a vehicle moves
end)

T.test("relevant events mark the manager dirty via subscriptions", function()
	reset({ area() })
	MA:on_start()              -- subscribes to alarm/secure/objective
	FIXTURE = { area() }
	MA:discover(0)             -- full after on_start reset
	local before = FIND_CALLS
	ALB.events:emit("bag_secured", { carry_id = "money" })
	MA:discover(0.1)           -- dirty from the event -> full
	T.eq(FIND_CALLS, before + 1)
	MA:on_stop()
end)
