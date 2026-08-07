-- Auto Loot Bots :: unit tests for drill management (v4)
--
-- Pure drill-selection logic and the drill_repair task-type wiring are tested here
-- with injected fake drill units (a TimerGui stub whose _jammed/_done are mutable).
-- The in-game adapters (the TimerGui:update tracking hook and the set_jammed
-- restart) are feature-detected and validated in-game, not offline.
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	_G.TimerGui = nil            -- clear any leaked capability stub between tests
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua")
	mock.load("core/blackboard.lua")
	mock.load("core/capabilities.lua")
	mock.load("net/sync.lua")
	mock.load("config.lua")
	mock.load("tasks/task.lua")
	mock.load("core/events.lua"); mock.load("core/registry.lua")
	mock.load("sensors.lua")
	mock.load("interaction/fsm.lua")
	mock.load("managers/interaction.lua")
	mock.load("managers/drills.lua")
	return _G.AutoLootBots
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end
local function bot(k) return { _alive = true, key = function() return k end,
	position = function() return P(0, 0) end } end

-- Fake drill unit with a mutable state table, as managers.enemy-style enumeration
-- + TimerGui would expose it.
local function drill_unit(k, state, x)
	local u
	-- One TimerGui per unit, kept across calls, so a test can observe what the
	-- restart path actually did to it.
	local tg = {
		_jammed = state.jammed, _done = state.done,
		_powered = state.powered ~= false, _started = state.started ~= false,
		calls = {},
	}
	function tg:set_jammed(v) self._jammed = v; self.calls[#self.calls + 1] = "set_jammed" end
	function tg:set_powered(v, e)
		self._powered = v
		self.calls[#self.calls + 1] = "set_powered"
	end
	-- Mirrors the real TimerGui:start -- idempotent on an already-started drill
	-- (it must NOT reset the timer), and it restores power and clears the jam.
	function tg:start(timer)
		self.calls[#self.calls + 1] = "start"
		if not self._started then
			self._started = true
			self.calls[#self.calls + 1] = "_start"
		end
		if not self._powered then self:set_powered(true) end
		if self._jammed then self:set_jammed(false) end
	end
	u = {
		_alive = true,
		_state = state,
		_tg = tg,
		key = function() return k end,
		position = function() return P(x or 0, 0) end,
		timer_gui = function(self) 
			local g = self._tg
			g._jammed = self._state.jammed
			g._done = self._state.done
			if self._state.powered ~= nil then g._powered = self._state.powered end
			return g
		end,
	}
	if state.interact_x then
		u.interaction = function()
			return { interact_position = function() return P(state.interact_x, 0) end }
		end
	end
	return u
end

--== pure ==================================================================

T.test("needs_attention: jammed and not done", function()
	local ALB = load()
	local DR = ALB.drills
	T.truthy(DR.needs_attention({ jammed = true, done = false }))
	T.falsy(DR.needs_attention({ jammed = false, done = false }))
	T.falsy(DR.needs_attention({ jammed = true, done = true }))
	T.falsy(DR.needs_attention(nil))
end)

T.test("needs_attention: an unpowered drill also needs a bot", function()
	-- Found in a live Bank Heist: the police cut the power, TimerGui:update
	-- returns early on `not self._powered` exactly as it does on `_jammed`, so the
	-- drill is just as stopped -- but v4 only looked at the jam flag and the crew
	-- walked past it.
	local ALB = load()
	local DR = ALB.drills
	T.truthy(DR.needs_attention({ jammed = false, powered = false, done = false }))
	T.truthy(DR.needs_attention({ jammed = true, powered = false, done = false }))
	T.falsy(DR.needs_attention({ jammed = false, powered = true, done = false }))
end)

T.test("needs_attention: a finished drill is never claimed, powered or not", function()
	local ALB = load()
	local DR = ALB.drills
	T.falsy(DR.needs_attention({ jammed = true, powered = false, done = true }))
	T.falsy(DR.needs_attention({ powered = false, done = true }))
end)

T.test("needs_attention: an absent power flag reads as powered", function()
	-- state() reports `powered = tg._powered ~= false`, but a caller passing a
	-- partial state table must not have it read as a power cut.
	local ALB = load()
	T.falsy(ALB.drills.needs_attention({ jammed = false, done = false }))
end)

T.test("select keeps only jammed drills and maps them to candidates", function()
	local ALB = load()
	local DR = ALB.drills
	local cands = DR.select({
		{ key = "d1", state = { jammed = true, done = false }, pos = P(1, 0), unit = "u1" },
		{ key = "d2", state = { jammed = false, done = false }, pos = P(2, 0), unit = "u2" },
	})
	T.eq(#cands, 1)
	T.eq(cands[1].resource, "d1")
	T.eq(cands[1].key, "d1")
end)

--== sensor ===============================================================

T.test("track + list returns fresh state and prunes dead drills", function()
	local ALB = load()
	local DR = ALB.drills
	local u1 = drill_unit("d1", { jammed = true, done = false }, 100)
	local u2 = drill_unit("d2", { jammed = false, done = false }, 200)
	DR:track(u1, 0); DR:track(u2, 0)
	local list = DR:list(1)
	T.eq(#list, 2)
	u1._alive = false             -- drill destroyed
	list = DR:list(2)
	T.eq(#list, 1)
	T.eq(list[1].key, "d2")
end)

--== task type ============================================================

local function enable_drills(ALB)
	_G.TimerGui = { set_jammed = function() end }   -- the capability probe checks this
	ALB.capabilities:detect()
	ALB.settings.drill_management = true
end

T.test("drill_repair discovers a candidate per stopped, tracked drill", function()
	local ALB = load()
	_G.TimerGui = { set_jammed = function() end }
	ALB.capabilities:detect()
	ALB.settings.drill_management = true
	local jammed = drill_unit("d1", { jammed = true, done = false }, 100)
	local fine = drill_unit("d2", { jammed = false, done = false }, 200)
	ALB.drills:track(jammed, 0); ALB.drills:track(fine, 0)
	local def = ALB.interaction:definition("drill_repair")
	local found = def.discover({ t = 0 })
	T.eq(#found, 1)
	T.eq(found[1].key, "d1")
end)

T.test("the definition reports the drill's position for the bot to walk to", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 400)
	ALB.drills:track(u, 0)
	local def = ALB.interaction:definition("drill_repair")
	local target = ALB.drills:list(0)[1]
	T.eq(def.interaction_pos(target).x, 400)
	T.truthy(def.can_interact(nil, target))
end)

T.test("still_needed goes false once the drill is running again", function()
	-- This is what the driver's VERIFY phase reads. v4 assumed the restart worked;
	-- now a restart that did not take is recorded as a failure instead.
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	ALB.drills:track(u, 0)
	local def = ALB.interaction:definition("drill_repair")
	local target = ALB.drills:list(0)[1]
	T.truthy(def.still_needed(target))
	u._state.jammed = false
	T.falsy(def.still_needed(target))
end)

T.test("exists goes false when the drill unit is gone", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	ALB.drills:track(u, 0)
	local def = ALB.interaction:definition("drill_repair")
	local target = ALB.drills:list(0)[1]
	T.truthy(def.exists(target))
	u._alive = false
	T.falsy(def.exists(target))
end)


T.test("drill_repair registers as an interaction, not a coordinator task", function()
	local ALB = load()
	T.truthy(ALB.interaction:definition("drill_repair"))
	T.eq(ALB.tasks:get("drill_repair"), nil,
		"the coordinator no longer executes this work")
end)

T.test("no drill work when the drill_control capability is unsupported", function()
	local ALB = load()
	ALB.settings.drill_management = true          -- enabled, but no TimerGui capability
	ALB.capabilities:detect()
	ALB.drills:track(drill_unit("d1", { jammed = true, done = false }, 100), 0)
	T.eq(#ALB.tasks:candidates({ t = 0 }), 0)
end)

T.test("no drill work when drill_management is disabled", function()
	local ALB = load()
	enable_drills(ALB)
	ALB.settings.drill_management = false
	ALB.drills:track(drill_unit("d1", { jammed = true, done = false }, 100), 0)
	T.eq(#ALB.tasks:candidates({ t = 0 }), 0)
end)




--============================================================================
-- restart: unjamming alone does not restart an unpowered drill
--============================================================================
-- Verified against the decompiled TimerGui (lib/units/props/timergui.lua):
--
--   start(timer)  guards the actual _start on `if not self._started`, so it is
--                 idempotent and does NOT reset an in-progress drill's timer.
--                 It then restores power and clears the jam. One call does the
--                 whole job.
--   set_jammed()  broadcasts sync_unit_event_id_16 itself.
--   set_powered() does NOT broadcast anything. The vanilla resume path syncs it
--                 separately via "set_mission_door_device_powered", and so must
--                 we, or the host sees a running drill and every client sees a
--                 dead one.

local function host(ALB, is_host)
	ALB.sync.is_host = function() return is_host ~= false end
	local sent = {}
	ALB.sync.broadcast = function(name, ...) sent[#sent + 1] = { name = name, ... }; return true end
	return sent
end

T.test("begin restarts the drill and reports whether it ran", function()
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	ALB.drills:track(u, 0)
	local def = ALB.interaction:definition("drill_repair")
	local target = ALB.drills:list(0)[1]
	T.truthy(def.begin(nil, target))
	T.falsy(u._tg._jammed)
end)

T.test("restart clears the jam", function()
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	T.truthy(ALB.drills:restart(u))
	T.falsy(u._tg._jammed)
end)

T.test("restart restores power to an unpowered drill", function()
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = false, powered = false, done = false }, 0)
	T.truthy(ALB.drills:restart(u))
	T.truthy(u._tg._powered, "unjamming alone leaves a power-cut drill dead")
end)

T.test("restart handles a drill that is both jammed and unpowered", function()
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = true, powered = false, done = false }, 0)
	T.truthy(ALB.drills:restart(u))
	T.falsy(u._tg._jammed)
	T.truthy(u._tg._powered)
end)

T.test("restart does not restart the timer on an already-running drill", function()
	-- start() is guarded by `if not self._started`, so a running drill keeps its
	-- progress. Resetting it would cost the crew the whole drill.
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = true, done = false, started = true }, 0)
	ALB.drills:restart(u)
	for _, c in ipairs(u._tg.calls) do
		T.falsy(c == "_start", "an in-progress drill must not be restarted from zero")
	end
end)

T.test("restart syncs the restored power to clients", function()
	-- set_powered does not broadcast; without this the host sees a running drill
	-- and every client sees a dead one.
	local ALB = load()
	local sent = host(ALB)
	local u = drill_unit("d1", { jammed = false, powered = false, done = false }, 0)
	ALB.drills:restart(u)
	local found = false
	for _, msg in ipairs(sent) do
		if msg.name == "set_mission_door_device_powered" then
			found = true
			T.eq(msg[2], true, "powered")
			T.eq(msg[3], false, "the jammed interaction must not be re-enabled")
		end
	end
	T.truthy(found, "the power restore must be broadcast")
end)

T.test("restart does not broadcast power for a drill that was only jammed", function()
	-- set_jammed syncs itself, so an extra power broadcast would be noise.
	local ALB = load()
	local sent = host(ALB)
	local u = drill_unit("d1", { jammed = true, powered = true, done = false }, 0)
	ALB.drills:restart(u)
	for _, msg in ipairs(sent) do
		T.falsy(msg.name == "set_mission_door_device_powered")
	end
end)

T.test("restart refuses to run on a client", function()
	local ALB = load()
	local sent = host(ALB, false)
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	T.falsy(ALB.drills:restart(u))
	T.truthy(u._tg._jammed, "a client must never mutate world state")
	T.eq(#sent, 0)
end)

T.test("restart survives a drill with no timer gui", function()
	local ALB = load()
	host(ALB)
	local ok = pcall(function()
		return ALB.drills:restart({ _alive = true, key = function() return "x" end })
	end)
	T.truthy(ok)
end)

--============================================================================
-- position: the root of a door-mounted drill is not where a bot can stand
--============================================================================

T.test("list prefers the interaction position over the unit root", function()
	-- A thermal drill is mounted ON the vault door, so its unit position can float
	-- above the floor or sit inside the door frame -- neither is on the navmesh.
	-- The interaction position is where the game itself expects a player to be.
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false, interact_x = 500 }, 100)
	ALB.drills:track(u, 0)
	local list = ALB.drills:list(0)
	T.eq(#list, 1)
	T.eq(list[1].pos.x, 500)
end)

T.test("list falls back to the unit position when there is no interaction", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 100)
	ALB.drills:track(u, 0)
	T.eq(ALB.drills:list(0)[1].pos.x, 100)
end)

T.test("list survives an interaction accessor that throws", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 100)
	u.interaction = function() error("boom") end
	ALB.drills:track(u, 0)
	T.eq(ALB.drills:list(0)[1].pos.x, 100, "a broken accessor must fall back, not drop the drill")
end)

--============================================================================
-- discovery: a drill the update hook never saw
--============================================================================

T.test("the fallback scan finds an untracked drill among the interactive units", function()
	-- The TimerGui:update hook installs lazily, so a drill that was already
	-- jammed when the module woke up can be missed entirely.
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 100)
	_G.managers.interaction = { _interactive_units = { u } }
	T.eq(#ALB.drills:list(0), 0, "not tracked yet")
	ALB.drills:_fallback_scan(0)
	T.eq(#ALB.drills:list(0), 1)
end)

T.test("the fallback scan ignores interactive units that are not drills", function()
	local ALB = load()
	_G.managers.interaction = { _interactive_units = {
		{ _alive = true, key = function() return "door" end },
		{ _alive = true, key = function() return "bag" end, timer_gui = function() return nil end },
	} }
	ALB.drills:_fallback_scan(0)
	T.eq(#ALB.drills:list(0), 0)
end)

T.test("the fallback scan does not disturb an already-tracked drill", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = true, done = false }, 100)
	ALB.drills:track(u, 5)
	_G.managers.interaction = { _interactive_units = { u } }
	ALB.drills:_fallback_scan(9)
	T.eq(#ALB.drills:list(0), 1, "one drill, not two")
end)

T.test("the fallback scan fails safe with no interaction manager", function()
	local ALB = load()
	_G.managers.interaction = nil
	local ok = pcall(function() ALB.drills:_fallback_scan(0) end)
	T.truthy(ok)
	T.eq(#ALB.drills:list(0), 0)
end)

T.test("the fallback scan fails safe when the unit list throws", function()
	local ALB = load()
	_G.managers.interaction = setmetatable({}, { __index = function() error("boom") end })
	local ok = pcall(function() ALB.drills:_fallback_scan(0) end)
	T.truthy(ok)
end)

--============================================================================
-- saws and drills without a TimerGui
--============================================================================
-- The inner vault cage saw was never picked up. Reading the decompiled source
-- (lib/units/props/drill.lua) shows why: `unit:base()` is the `Drill` extension,
-- and it carries its OWN _jammed/_powered plus the is_drill/is_saw flags. v4 read
-- state exclusively from `unit:timer_gui()` and returned nil without one, so any
-- device whose timer gui is absent -- or whose state moved on base first -- was
-- invisible to the crew.
--
-- Direction of authority matters and is asserted below: TimerGui:_set_jammed and
-- _set_powered both END by calling base():set_jammed / base():set_powered, and
-- TimerGui:_start calls base():start(). TimerGui drives base, never the reverse.
-- So state is READ from both (either stopping means stopped) but WRITTEN through
-- the timer gui whenever there is one -- writing to base directly would leave the
-- two extensions disagreeing, and neither Drill:set_jammed nor Drill:set_powered
-- broadcasts anything to peers.

-- A saw: a Drill base extension, no timer gui at all.
local function saw_unit(k, state, x)
	local base = {
		is_saw = true,
		_jammed = state.jammed and true or false,
		_powered = state.powered ~= false,
		calls = {},
	}
	function base:set_jammed(v) self._jammed = v; self.calls[#self.calls + 1] = "set_jammed" end
	function base:set_powered(v) self._powered = v; self.calls[#self.calls + 1] = "set_powered" end
	function base:start() self.calls[#self.calls + 1] = "start" end
	return {
		_alive = true, _base = base,
		key = function() return k end,
		position = function() return P(x or 0, 0) end,
		base = function(self) return self._base end,
	}
end

T.test("state reads a saw that has no timer gui at all", function()
	local ALB = load()
	local u = saw_unit("s1", { jammed = true }, 0)
	local st = ALB.drills:state(u)
	T.truthy(st, "a saw must not be invisible just because it has no timer gui")
	T.truthy(st.jammed)
end)

T.test("state reads a power-cut saw", function()
	local ALB = load()
	local st = ALB.drills:state(saw_unit("s1", { jammed = false, powered = false }, 0))
	T.eq(st.powered, false)
	T.truthy(ALB.drills.needs_attention(st))
end)

T.test("state is nil only when the unit is neither a timer device nor a drill base", function()
	local ALB = load()
	T.eq(ALB.drills:state({ _alive = true, key = function() return "x" end }), nil)
end)

T.test("state treats the device as stopped if EITHER extension says so", function()
	-- They can disagree briefly: a mission script can move base while the timer
	-- gui has not caught up. Needing a bot is the safe reading of either.
	local ALB = load()
	local u = drill_unit("d1", { jammed = false, done = false }, 0)
	u._base = { is_drill = true, _jammed = true, _powered = true }
	u.base = function(self) return self._base end
	T.truthy(ALB.drills:state(u).jammed)
end)

T.test("a running device with both extensions healthy needs no attention", function()
	local ALB = load()
	local u = drill_unit("d1", { jammed = false, done = false }, 0)
	u._base = { is_drill = true, _jammed = false, _powered = true }
	u.base = function(self) return self._base end
	T.falsy(ALB.drills.needs_attention(ALB.drills:state(u)))
end)

T.test("restart drives a saw through its base when there is no timer gui", function()
	local ALB = load()
	host(ALB)
	local u = saw_unit("s1", { jammed = true, powered = false }, 0)
	T.truthy(ALB.drills:restart(u))
	T.falsy(u._base._jammed)
	T.truthy(u._base._powered)
end)

T.test("restart does NOT touch base directly when a timer gui exists", function()
	-- TimerGui:_set_jammed/_set_powered already call through to base, and they are
	-- the only ones that broadcast. Writing to both would double-apply and could
	-- leave the two extensions disagreeing.
	local ALB = load()
	host(ALB)
	local u = drill_unit("d1", { jammed = true, done = false }, 0)
	u._base = { is_drill = true, _jammed = true, _powered = true, calls = {} }
	function u._base:set_jammed(v) self._jammed = v; self.calls[#self.calls + 1] = "set_jammed" end
	u.base = function(self) return self._base end
	ALB.drills:restart(u)
	T.eq(#u._base.calls, 0, "the timer gui is the authority; base follows it")
	T.falsy(u._tg._jammed, "...and the timer gui was still cleared")
end)

T.test("the fallback scan finds a saw by its base flags", function()
	local ALB = load()
	local u = saw_unit("s1", { jammed = true }, 0)
	_G.managers.interaction = { _interactive_units = { u } }
	ALB.drills:_fallback_scan(0)
	T.eq(#ALB.drills:list(0), 1, "is_saw must be enough to recognise it")
end)

T.test("the fallback scan finds a hacking device by its base flag", function()
	local ALB = load()
	local u = saw_unit("h1", { jammed = true }, 0)
	u._base.is_saw = nil
	u._base.is_hacking_device = true
	_G.managers.interaction = { _interactive_units = { u } }
	ALB.drills:_fallback_scan(0)
	T.eq(#ALB.drills:list(0), 1)
end)

T.test("the fallback scan still ignores unrelated interactive units", function()
	local ALB = load()
	_G.managers.interaction = { _interactive_units = {
		{ _alive = true, key = function() return "door" end,
			base = function() return { is_door = true } end },
	} }
	ALB.drills:_fallback_scan(0)
	T.eq(#ALB.drills:list(0), 0)
end)

T.test("a stopping device announces itself through the Drill hooks", function()
	-- The reliable discovery path: PostHooks on Drill:set_jammed / set_powered, so
	-- a device registers at the moment it stops rather than waiting to be found.
	-- PostHooks observe only -- the game has already applied the change.
	local ALB = load()
	local hooked = {}
	_G.Hooks = { PostHook = function(_, class, method, _id, fn)
		hooked[method] = fn
	end }
	_G.Drill = {
		set_jammed = function() end,
		set_powered = function() end,
	}
	ALB.drills:_install_hooks()
	T.truthy(hooked.set_jammed, "the jam hook must be installed")
	T.truthy(hooked.set_powered, "the power hook must be installed")

	local u = saw_unit("s1", { jammed = true }, 0)
	hooked.set_jammed({ _unit = u }, true)
	T.eq(#ALB.drills:list(0), 1, "the saw registered itself when it jammed")
	_G.Hooks, _G.Drill = nil, nil
end)

T.test("the Drill hooks install even with no TimerGui present", function()
	local ALB = load()
	local hooked = {}
	_G.Hooks = { PostHook = function(_, _c, method, _id, fn) hooked[method] = fn end }
	_G.TimerGui = nil
	_G.Drill = { set_jammed = function() end, set_powered = function() end }
	ALB.drills:_install_hooks()
	T.truthy(ALB.drills._hooked, "a saw-only map must still get discovery")
	T.truthy(hooked.set_jammed)
	_G.Hooks, _G.Drill = nil, nil
end)

T.test("the capability probe accepts a Drill base with no TimerGui", function()
	local ALB = load()
	_G.TimerGui = nil
	_G.Drill = { set_jammed = function() end }
	ALB.capabilities:detect()
	T.truthy(ALB.capabilities:supported("drill_control"),
		"a map whose only device is a saw must not disable the module")
	_G.Drill = nil
end)

T.test("the capability probe still rejects a game with neither class", function()
	local ALB = load()
	_G.TimerGui, _G.Drill = nil, nil
	ALB.capabilities:detect()
	T.falsy(ALB.capabilities:supported("drill_control"))
end)

T.test("a hook firing outside a scan does not need a timestamp", function()
	local ALB = load()
	local ok = pcall(function() return ALB.drills:_now() end)
	T.truthy(ok, "_now must be guarded -- the Drill hooks fire outside our tick")
end)
