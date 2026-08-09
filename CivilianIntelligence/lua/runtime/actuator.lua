-- Civilian Intelligence :: the actuator
--
-- The timing levers: everything the mod does by moving a callback vanilla already
-- scheduled. This is where invariants I1 and I2 stop being arithmetic and become
-- engine state.
--
-- Every lever adjusts a value vanilla is ABOUT TO READ. None of them decides
-- anything: vanilla still chooses whether the civilian panics, where they hide,
-- whether they call the police and whether they drop. The mod only changes when, and
-- by how much -- which is why other mods hooking the same functions keep working.
--
-- Each write below names the vanilla line that consumes it, because that is the fact
-- a future reader has to verify:
--
--   1 reaction    CivilianLogicIdle.on_alert scheduled my_data.delayed_alert_id
--   2 reporting   CivilianLogicFlee.enter reads data.call_police_delay_t
--   4 evacuation  CivilianLogicFlee.schedule_run_away_clbk reads data.run_away_next_chk_t
--
-- Lever 5 (intimidation compliance) is a pre/post bracket around a meter rather
-- than a rescheduled callback, so it lives in runtime/submission.lua.

local CI = _G.CivilianIntelligence
local U = CI.util

local AC = {}
CI.actuator = AC

local function now()
	return CI.controller.now()
end

--============================================================================
-- the shared timing guard
--============================================================================

-- Move a scheduled callback LATER by `added` seconds. Never earlier -- that is
-- invariant I1/I2, and this is the only function in the mod that touches a
-- callback's time, so the guarantee holds in one place rather than four.
--
-- Two conditions have to be met before the engine is touched at all:
--   * the delay must be positive. Zero means the civilian is sure, and a sure
--     civilian gets vanilla's own timing -- not a redundant reschedule to the same
--     instant;
--   * the id must actually be registered in the logic's own bookkeeping.
--     EnemyManager:reschedule_delayed_clbk raises a debug_pause for an id it does
--     not hold, so calling it optimistically would fill the log with engine
--     complaints on every alert.
function AC.delay_callback(my_data, id, added)
	local extra = U.num(added, 0)
	if extra <= 0 then return false end
	if type(my_data) ~= "table" or type(id) ~= "string" then return false end
	if not U.get(my_data, "delayed_clbks", id) then return false end

	local managers = rawget(_G, "managers")
	local enemy = managers and managers.enemy
	if not enemy then return false end

	local scheduled = AC.scheduled_time(enemy, id)
	if scheduled == nil then return false end

	-- U.call yields nil both when the method is missing and when it threw, and it
	-- cannot distinguish those from a method that legitimately returns nil -- which
	-- reschedule_delayed_clbk does. So success is confirmed by reading the schedule
	-- back rather than by trusting the call, and a build that cannot reschedule is
	-- reported as a failure instead of a silent no-op.
	U.call(enemy, "reschedule_delayed_clbk", id, scheduled + extra)

	local now_scheduled = AC.scheduled_time(enemy, id)
	return now_scheduled ~= nil and now_scheduled > scheduled
end

-- When a delayed callback is currently due. Read from EnemyManager's own pending
-- list, which is the only place the time exists -- vanilla exposes no getter.
--
-- Guarded and bounded: an engine build that stores this differently, or a list that
-- has grown implausibly long, costs the lever rather than the frame. Losing the
-- lever means that civilian behaves exactly as vanilla, which is always a safe
-- answer.
AC.MAX_SCAN = 512

function AC.scheduled_time(enemy, id)
	local list = rawget(enemy, "_delayed_clbks")
	if type(list) ~= "table" then return nil end

	local limit = math.min(#list, AC.MAX_SCAN)
	for i = 1, limit do
		local entry = list[i]
		if type(entry) == "table" and entry[1] == id then
			return U.num(entry[2], nil)
		end
	end
	return nil
end

--============================================================================
-- lever 1 -- hesitate before panicking
--============================================================================
-- CivilianLogicIdle.on_alert creates the callback that moves this civilian from idle
-- to flee ONCE -- it is guarded by `if not my_data.delayed_alert_id then`
-- (civilianlogicidle.lua:221-228). But on_alert itself is called many times while
-- that callback is pending: by real alerts, and by _upd_detection on every detection
-- pass (:397-411).
--
-- So the delay must be applied only on the call that actually CREATED the callback.
-- Applying it per alert compounded without bound -- measured at 16.7s against a
-- 2.5s ceiling -- and a callback pushed forward faster than the clock advances is a
-- civilian that never panics at all.
--
-- `seen` records the id this civilian has already been charged for. It is keyed by
-- the logic's own internal_data table, which vanilla replaces on every logic
-- transition, so the entry becomes unreachable exactly when the callback does.

local delayed_alerts = setmetatable({}, { __mode = "k" })

function AC.hesitate_reaction(data, intent)
	if type(data) ~= "table" or type(intent) ~= "table" then return false end
	local my_data = data.internal_data
	if type(my_data) ~= "table" then return false end

	local id = my_data.delayed_alert_id
	if type(id) ~= "string" then
		-- Vanilla returned without scheduling anything (a tied civilian, an
		-- intimidation, an obstructed alert). Forget any previous charge so the next
		-- genuine escalation is delayed again.
		delayed_alerts[my_data] = nil
		return false
	end

	if delayed_alerts[my_data] == id then return false end
	delayed_alerts[my_data] = id

	return AC.delay_callback(my_data, id, intent.react_delay_s)
end

--============================================================================
-- lever 2 -- hesitate before reporting
--============================================================================
-- This lever originally wrote data.call_police_delay_t, which CivilianLogicFlee.enter
-- reads as `math.max(data.call_police_delay_t or 0, t + lerp(1, 10, random))`
-- (civilianlogicflee.lua:95-101). That looked structurally safe and was completely
-- inert: CivilianLogicIdle._delayed_alert_clbk sets the same field to
-- `t + 20 + 10*random()` BEFORE transitioning to flee (civilianlogicidle.lua:257),
-- and CopLogicBase._exit is a synchronous set_logic (coplogicbase.lua:177), so by the
-- time enter runs the field already holds t+20..30 -- always beyond this lever's
-- 15s ceiling, so the write never happened.
--
-- Writing that field EARLIER, from a pre-hook on _delayed_alert_clbk, would be worse:
-- vanilla's `or` would keep our value, replacing a [20,30] roll with a smaller fixed
-- one and calling the police SOONER. That is invariant I1 inverted.
--
-- So the lever now moves the scheduled callback instead, exactly as lever 1 does.
-- flee.enter registers "civ_call_police"..key through CopLogicBase.add_delayed_clbk,
-- so it is in my_data.delayed_clbks and can be pushed later through the one guarded
-- path -- monotone by construction, and bounded by report_delay_max_s.
--
-- Applied once per flee episode, for the same reason as lever 1.

local delayed_reports = setmetatable({}, { __mode = "k" })

function AC.hesitate_report(data, intent)
	if type(data) ~= "table" or type(intent) ~= "table" then return false end
	local my_data = data.internal_data
	if type(my_data) ~= "table" then return false end

	local id = my_data.call_police_clbk_id
	if type(id) ~= "string" then
		delayed_reports[my_data] = nil
		return false
	end

	if delayed_reports[my_data] == id then return false end
	delayed_reports[my_data] = id

	return AC.delay_callback(my_data, id, intent.report_delay_s)
end

--============================================================================
-- lever 3 -- REMOVED
--============================================================================
-- This lever set my_data.avoid_pos before CivilianLogicFlee._find_hide_cover ran,
-- pointing the cover search at the threat the civilian remembered.
--
-- It is gone because vanilla already does the same job better.
-- CivilianLogicFlee._run_away_from_alert sets my_data.avoid_pos itself
-- (civilianlogicflee.lua:432-453) from the alert that caused the panic -- which is
-- strictly more current than anything remembered -- and for a `bullet` alert it
-- projects the civilian's position onto the shot line rather than using the
-- epicentre, so the civilian moves out of the line of fire rather than merely away
-- from a point. Overwriting that with an older position replaced better information
-- with worse, and never cleared the field afterwards.
--
-- There is no vanilla capability here the mod can improve on, so the lever, its
-- hook, its capability entry and the hide_bias setting that fed it have all been
-- removed rather than repaired.

--============================================================================
-- lever 4 -- spread the run for the exit
--============================================================================
-- CivilianLogicFlee.schedule_run_away_clbk reads data.run_away_next_chk_t, falling
-- back to a random draw from char_tweak.run_away_delay.
--
-- This is the ONE lever allowed to move earlier as well as later, because its shift
-- is symmetric by construction (see mind/decide.lua): it widens the spread of
-- departure times without moving the mean, so the number of civilians still present
-- at any moment is unchanged on average. It is never pulled into the past.

-- APPLIED ONCE PER SCHEDULED CHECK. data.run_away_next_chk_t lives on the persistent
-- logic data and survives logic transitions, and CivilianLogicFlee.enter runs again
-- every time a civilian cycles flee -> surrender -> flee (routine when players shout
-- at fleeing civilians). Adding a fixed per-civilian shift on each entry compounded
-- one-directionally -- measured at 5.7s past a 4s spread after five re-entries --
-- which is the symmetry claim broken by bookkeeping rather than by arithmetic.
--
-- The shift is recorded against the value it produced, so re-entering flee with the
-- same pending check is a no-op, while a genuinely new check (vanilla rewrites it in
-- clbk_chk_run_away, civilianlogicflee.lua:1051) is shifted afresh.

local shifted_evacuations = setmetatable({}, { __mode = "k" })

function AC.shift_evacuation(data, intent)
	if type(data) ~= "table" or type(intent) ~= "table" then return false end

	local shift = U.num(intent.evac_shift_s, 0)
	if shift == 0 then return false end

	local t = now()

	local base = U.num(data.run_away_next_chk_t, nil)

	-- Already shifted this check; re-entering flee must not charge it again.
	if base ~= nil and shifted_evacuations[data] == base then return false end

	-- With no pending check, the midpoint of vanilla's own range is the honest base:
	-- it is the mean of the draw being replaced, so the shift stays centred on it.
	if base == nil then
		local range = U.get(data, "char_tweak", "run_away_delay")
		local lo, hi = U.num(U.get(range, 1), nil), U.num(U.get(range, 2), nil)
		if lo == nil or hi == nil then return false end
		base = t + (lo + hi) * 0.5
	end

	local shifted = math.max(t, base + shift)
	data.run_away_next_chk_t = shifted
	shifted_evacuations[data] = shifted
	return true
end
