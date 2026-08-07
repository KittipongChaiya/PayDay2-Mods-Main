-- Auto Loot Bots :: drill management (v4)
--
-- The first real mission-object task type on the v4 coordinator: keep drills/saws
-- running by sending a free bot to a jammed one and restarting it. Pure selection
-- logic (which drill needs attention) is unit-tested; the two game-touching pieces
-- are feature-detected and fail safe:
--   * discovery -- devices report themselves three ways, so nothing is invisible:
--     a PostHook on TimerGui:update (every running timer device, every frame),
--     PostHooks on Drill:set_jammed / set_powered (the moment ANY device stops --
--     including a saw with no timer gui), and a throttled sweep of the
--     interaction manager for anything that stopped before the hooks existed;
--   * restart   -- timer_gui():start(), which is idempotent (it will not reset a
--     running drill) and covers BOTH stop states: it clears the jam and restores
--     power. The jam clear syncs itself; the power restore does not, so this
--     module broadcasts that separately.
-- State lives on TWO extensions and both are read: unit:timer_gui() (the screen
-- and timer) and unit:base() (the Drill extension, which carries its own
-- _jammed/_powered and the is_drill/is_saw/is_hacking_device flags). The inner
-- vault cage saw is a Drill base with NO timer gui, which is why a timer-gui-only
-- reading could not see it at all. Writes still go through the timer gui wherever
-- there is one, because it drives base and is the only path that syncs.
--
-- If neither class is present the whole module quietly disables (capability probe),
-- and the feature ships OFF by default (a new bot capability) until validated
-- in-game. The bot physically paths to the drill and restarts it on arrival, so it
-- costs the same time a player would spend -- vanilla balance is preserved.

local ALB = _G.AutoLootBots

ALB.drills = ALB.drills or (ALB.Manager and ALB.Manager.new("drills")) or { name = "drills", enabled = true }
local DR = ALB.drills

DR._tracked = DR._tracked or {}   -- unit_key -> { unit, last_seen }
DR._hooked = DR._hooked or false
DR._next_scan = DR._next_scan or 0

local function is_alive(u)
	local a = rawget(_G, "alive")
	if a then return a(u) and true or false end
	return u ~= nil
end

--== pure selection ==========================================================

-- A drill needs a bot when it is stopped and not finished.
--
-- STOPPED MEANS TWO THINGS, not one. v4 only looked at the jam flag, but
-- TimerGui:update returns early on `not self._powered` exactly as it does on
-- `self._jammed` -- so a drill whose power the police cut (common on Bank Heist,
-- and any map with a breaker) is every bit as stopped, and the crew walked
-- straight past it. Both states are fixed by the same trip and the same call.
--
-- A state table with no `powered` field reads as powered: partial states come
-- from callers, and treating a missing flag as a power cut would have bots
-- servicing healthy drills.
function DR.needs_attention(state)
	if not state or state.done then return false end
	local stopped = state.jammed or (state.powered == false)
	return stopped and true or false
end

-- Map a list of drill records { key, state, pos, unit } to repair candidates.
function DR.select(drills)
	local out = {}
	for i = 1, #drills do
		local d = drills[i]
		if DR.needs_attention(d.state) and d.pos then
			out[#out + 1] = { resource = d.key, key = d.key, pos = d.pos, unit = d.unit }
		end
	end
	return out
end

--== sensor (feature-detected reads, guarded) ================================

-- True if `base` is a drill-family device: a drill, a saw, or a hacking device.
-- These flags are set by the game's own Drill extension and are what vanilla
-- itself tests (playerstandard's melee restart, the interaction ext, the group AI
-- giveaway classifier), so they are the reliable way to recognise one.
function DR.is_drill_base(base)
	if type(base) ~= "table" then return false end
	return (base.is_drill or base.is_saw or base.is_hacking_device) and true or false
end

-- Live state of a drill-family device, or nil if it is not one of them.
--
-- TWO EXTENSIONS HOLD THIS STATE, not one. `unit:timer_gui()` is the screen and
-- timer; `unit:base()` is the Drill extension, and it carries its own _jammed and
-- _powered. The inner vault cage saw is the case that exposed the difference: it
-- is a Drill base with no timer gui, so v4 -- which read the timer gui and
-- returned nil without one -- could not see it at all, and the crew walked past a
-- broken saw indefinitely.
--
-- Both are read and the answers merged pessimistically: if EITHER says jammed or
-- unpowered, the device is stopped. They can disagree for a moment (a mission
-- script can move base before the timer gui catches up), and "needs a bot" is the
-- safe reading of a disagreement.
function DR:state(unit)
	local ok, s = pcall(function()
		local tg = unit.timer_gui and unit:timer_gui() or nil
		local base = unit.base and unit:base() or nil
		local is_device = DR.is_drill_base(base)
		if not tg and not is_device then return nil end

		local jammed, powered, done, running = false, true, false, false
		if tg then
			jammed = tg._jammed and true or false
			done = tg._done and true or false
			powered = tg._powered ~= false
			running = tg._started and true or false
		end
		if is_device then
			jammed = jammed or (base._jammed and true or false)
			powered = powered and (base._powered ~= false)
			running = running or (base.started and true or false)
		end
		return { jammed = jammed, done = done, powered = powered, running = running,
			has_timer_gui = tg ~= nil }
	end)
	if ok then return s end
	return nil
end

-- Record / refresh a drill unit (called from the TimerGui:update hook).
function DR:track(unit, now)
	if not is_alive(unit) then return end
	local ok, key = pcall(function() return unit:key() end)
	if not ok or key == nil then return end
	self._tracked[key] = { unit = unit, last_seen = now or 0 }
end

-- Where a bot should stand to work on this drill.
--
-- NOT the unit's own position. A thermal drill is mounted ON the vault door, so
-- its root can float above the floor or sit inside the door frame -- neither is a
-- point the navmesh knows about, which is why pathing to it failed outright. The
-- interaction position is the point the game itself uses to decide whether a
-- player is close enough to interact, so it is by construction reachable.
-- Falls back to the unit position when there is no interaction extension.
function DR:interaction_pos(unit)
	local ok, p = pcall(function()
		local ix = unit.interaction and unit:interaction()
		return ix and ix.interact_position and ix:interact_position() or nil
	end)
	if ok and p then return p end
	local okp, up = pcall(function() return unit:position() end)
	if okp then return up end
	return nil
end

-- Tracked drills with fresh state, pruning any whose unit died.
function DR:list(now)
	local out = {}
	for key, rec in pairs(self._tracked) do
		local unit = rec.unit
		if not is_alive(unit) then
			self._tracked[key] = nil
		else
			local st = self:state(unit)
			if st then
				out[#out + 1] = { key = key, unit = unit, state = st,
					pos = self:interaction_pos(unit) }
			end
		end
	end
	return out
end

-- Sweep the interaction manager's registered units for drills the discovery hook
-- never saw.
--
-- The hook rides TimerGui:update and installs lazily (only once drill management
-- is enabled and the API is present), so a drill that was already jammed when the
-- module woke up -- or one whose extension update was disabled -- never announces
-- itself and is invisible to the crew forever. This is the cheap backstop: a walk
-- of a list the game already maintains, filtered to units that have a timer gui.
-- Fully guarded; a missing or throwing manager simply finds nothing.
function DR:_fallback_scan(now)
	local m = rawget(_G, "managers")
	local ok, units = pcall(function()
		local im = m and m.interaction
		return im and im._interactive_units or nil
	end)
	if not ok or type(units) ~= "table" then return 0 end
	local found = 0
	for _, unit in pairs(units) do
		if is_alive(unit) then
			-- Recognise a device by EITHER a timer gui or the Drill base flags. The
			-- vault cage saw has the flags and no timer gui, so a timer-gui-only
			-- test misses it entirely.
			local okt, is_device = pcall(function()
				if unit.timer_gui and unit:timer_gui() then return true end
				return DR.is_drill_base(unit.base and unit:base() or nil)
			end)
			if okt and is_device then
				local okk, key = pcall(function() return unit:key() end)
				if okk and key ~= nil and not self._tracked[key] then
					self:track(unit, now)
					found = found + 1
				end
			end
		end
	end
	if found > 0 then
		ALB.logger:info(ALB.logger.SUB.drills, nil,
			"fallback scan picked up %d drill(s) the update hook had missed", found)
	end
	return found
end

--== restart adapter (host-only; jam syncs itself, power does not) ============

-- Bring a stopped drill back to work.
--
-- Verified against the decompiled TimerGui (lib/units/props/timergui.lua):
--
--   start(timer)  wraps the real _start in `if not self._started`, so it is
--                 IDEMPOTENT -- calling it on a running drill does not reset the
--                 timer, which would cost the crew all its progress. It then
--                 restores power and clears the jam, so one call covers both
--                 failure modes. (v4 called set_jammed(false) alone, which leaves
--                 a power-cut drill just as dead as it found it.)
--   set_jammed()  broadcasts sync_unit_event_id_16 for itself.
--   set_powered() broadcasts NOTHING. Vanilla's own resume path syncs it
--                 separately via "set_mission_door_device_powered", and so must
--                 we -- otherwise the host sees a running drill and every client
--                 sees a dead one, which is exactly the desync this mod's sync
--                 wrapper exists to prevent.
--
-- The power broadcast is only sent when power was actually restored, so an
-- ordinary jam clear stays a single synced event.
function DR:restart(unit)
	if not (ALB.sync and ALB.sync.is_host and ALB.sync.is_host()) then return false end
	local was_unpowered = false
	local ok = pcall(function()
		local tg = unit.timer_gui and unit:timer_gui() or nil
		if tg then
			-- The timer gui is the AUTHORITY. TimerGui:_set_jammed and _set_powered
			-- both end by calling base():set_jammed / base():set_powered, and
			-- TimerGui:_start calls base():start() -- so driving the timer gui
			-- drives base too. Writing to base as well would double-apply and could
			-- leave the two extensions disagreeing, and Drill:set_jammed /
			-- Drill:set_powered broadcast nothing, so base is not a shortcut to
			-- clients either.
			was_unpowered = (tg._powered == false)
			if tg.start then
				tg:start()
			elseif tg.set_jammed then
				-- Older/partial TimerGui: at least clear the jam.
				tg:set_jammed(false)
			end
			return
		end

		-- No timer gui (the vault cage saw). Base is then the only state there is,
		-- so drive it directly -- and in the same order start() would have used.
		local base = unit.base and unit:base() or nil
		if not DR.is_drill_base(base) then return end
		was_unpowered = (base._powered == false)
		if base._powered == false and base.set_powered then base:set_powered(true) end
		if base._jammed and base.set_jammed then base:set_jammed(false) end
		if base.start then base:start() end
	end)
	if not ok then return false end
	if was_unpowered and ALB.sync and ALB.sync.broadcast then
		-- `false` for enable_interaction: that flag re-arms the drill's *jammed*
		-- interaction prompt, which is the opposite of what restoring power means.
		ALB.sync.broadcast("set_mission_door_device_powered", unit, true, false)
	end
	ALB.logger:info(ALB.logger.SUB.drills, nil, "restarted a %s drill",
		was_unpowered and "power-cut" or "jammed")
	return true
end

--== interaction definition =================================================
-- Migrated off the coordinator's task registry onto the v5 interaction driver.
--
-- What that buys, concretely: the restart is now VERIFIED rather than assumed.
-- v4 called set_jammed and declared the task done; if the drill did not actually
-- resume -- power still cut, a sequence that did not fire -- nothing noticed, and
-- the bot walked away from a drill that was still broken. The driver's VERIFY
-- phase re-reads needs_attention afterwards and records `not_verified` when the
-- effect did not land, which is the difference between a fix and a gesture.
--
-- It also means a bot going down mid-repair frees the drill within a scan rather
-- than at the 20-second task timeout, and a drill whose repair failed goes on
-- cooldown instead of being immediately retried by the next bot.

local DRILL_DEF = {
	id = "drill_repair",
	enabled = function()
		if not (ALB.settings and ALB.settings.drill_management) then return false end
		return (ALB.capabilities and ALB.capabilities:supported("drill_control")) and true or false
	end,
	discover = function(ctx)
		-- Lazy + idempotent: only reached when the module is enabled AND capable,
		-- so a default (disabled) heist installs no hooks and does no tracking.
		DR:_install_hooks()
		local now = (ctx and ctx.t) or 0
		DR:_maybe_fallback_scan(now)
		return DR.select(DR:list(now))
	end,
	interaction_pos = function(target) return target.pos end,
	exists = function(target) return is_alive(target.unit) end,
	still_needed = function(target) return DR.needs_attention(DR:state(target.unit)) end,
	can_interact = function(_bot, target) return target.pos ~= nil end,
	begin = function(_bot, target) return DR:restart(target.unit) end,
	-- The restart is a single synchronous call, so there is nothing to wait out;
	-- whether it WORKED is the verify phase's question, not this one's.
	interaction_done = function() return true end,
}

-- Capability probe: the drill API must be present (the public syncing setter).
if ALB.capabilities then
	ALB.capabilities:register("drill_control", function()
		local TG = rawget(_G, "TimerGui")
		-- start() is what the restart path calls now; set_jammed is kept in the
		-- probe because it is the fallback when start is somehow absent. The Drill
		-- base extension alone is also enough: a vault cage saw has no timer gui,
		-- and its jam and power live entirely on base.
		if TG and (TG.start or TG.set_jammed) then return true end
		local D = rawget(_G, "Drill")
		return (D and D.set_jammed) and true or false
	end)
end
if ALB.interaction then ALB.interaction:register_definition(DRILL_DEF) end

--== drill discovery hook (feature-detected, installed once) ==================

function DR:_install_hooks()
	if self._hooked then return end
	if not rawget(_G, "Hooks") then return end
	local installed = false

	-- Primary: every running timer device announces itself each frame.
	local TG = rawget(_G, "TimerGui")
	if TG and TG.update then
		local ok = pcall(function()
			Hooks:PostHook(TG, "update", "AutoLootBots_TimerGuiUpdate", function(tg, unit, t, _dt)
				local u = unit or tg._unit
				if u then ALB.drills:track(u, t) end
			end)
		end)
		installed = installed or ok
	end

	-- The device announces itself at the MOMENT IT STOPS. This is the reliable
	-- path for anything the update hook cannot see: a saw with no timer gui, a
	-- device whose extension update is disabled, or one that stopped before the
	-- module woke up. Both are on the Drill base extension, which every drill, saw
	-- and hacking device has.
	--
	-- These are PostHooks on a setter, so they observe and never influence: the
	-- game has already applied the change by the time we record the unit.
	local D = rawget(_G, "Drill")
	if D then
		local function announce(drill)
			local u = drill and drill._unit
			if u then ALB.drills:track(u, ALB.drills:_now()) end
		end
		if D.set_jammed then
			local ok = pcall(function()
				Hooks:PostHook(D, "set_jammed", "AutoLootBots_DrillJammed",
					function(drill) announce(drill) end)
			end)
			installed = installed or ok
		end
		if D.set_powered then
			local ok = pcall(function()
				Hooks:PostHook(D, "set_powered", "AutoLootBots_DrillPowered",
					function(drill) announce(drill) end)
			end)
			installed = installed or ok
		end
	end

	if installed then self._hooked = true end
end

-- Game time, guarded: the Drill hooks fire outside our scan and have no `t`.
function DR:_now()
	local ok, t = pcall(function() return TimerManager:game():time() end)
	if ok and type(t) == "number" then return t end
	return 0
end

-- Note: the TimerGui discovery hook is installed lazily from the task's
-- candidates() (only when drill_management is enabled AND the drill API exists),
-- not here -- so a default (disabled) heist installs nothing and does no tracking.
-- The fallback scan walks every registered interactive unit, so it is throttled
-- rather than run on every candidates() call. The hook remains the primary
-- discovery path; this only has to catch what the hook missed.
function DR:_maybe_fallback_scan(now)
	if now < (self._next_scan or 0) then return end
	self._next_scan = now + ((ALB.C and ALB.C.drill_scan_interval) or 5)
	self:_fallback_scan(now)
end

function DR:on_start() self._tracked = {}; self._next_scan = 0 end
function DR:on_stop() self._tracked = {}; self._next_scan = 0 end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(DR)
end

return DR
