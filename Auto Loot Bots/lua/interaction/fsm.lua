-- Auto Loot Bots :: interaction state machine (v5 execution)
--
-- WHY THIS EXISTS. v4 executes a mission-object task as a single objective with a
-- completion callback and one coarse 30-second timeout. That is enough when
-- everything works, and badly under-specified when it does not: there is no way
-- to distinguish "the bot could not path there" from "the bot arrived and the
-- interaction failed" from "somebody else fixed it on the way", the reservation
-- is held for the whole timeout regardless, and a bot that goes down mid-task
-- keeps its target locked until the clock runs out. In play that shows up as
-- drills nobody attends and bots that appear to hand a job back and forth.
--
-- This is the same work expressed as an explicit state machine, so every one of
-- those cases has a name, a bound, and a defined exit.
--
--   IDLE -> RESERVED -> NAVIGATE -> ACQUIRE -> VALIDATE -> BEGIN -> ACTIVE
--        -> VERIFY -> COMPLETED
--   ...with FAILED reachable from every working state.
--
-- FOUR PROPERTIES THE SHAPE BUYS
--
--  1. FAILOVER IS CHECKED EVERYWHERE. Losing the reservation, losing the bot, or
--     losing the target ends the instance from ANY working state, immediately --
--     not at the next timeout. A downed bot releases its drill within a scan.
--
--  2. TIMEOUTS ARE PER PHASE, PLUS ONE CUMULATIVE. Each phase has its own bound
--     so a failure is attributed to the phase that actually failed. On top of
--     that, a single cumulative budget covers NAVIGATE through VALIDATE: those
--     three can oscillate between each other when `at_position` flickers at the
--     edge of the arrival radius, and per-phase clocks that keep resetting would
--     let that run forever. The cumulative one cannot be reset by oscillation.
--
--  3. THE WORK IS RE-CHECKED BEFORE IT IS DONE. VALIDATE exists so a bot that
--     walked twenty metres to a drill a player already fixed completes quietly
--     instead of performing a pointless interaction.
--
--  4. THE EFFECT IS VERIFIED, NOT ASSUMED. VERIFY re-reads the target after the
--     interaction. "I called the function" is not the same as "it worked", and
--     the difference is exactly the bug where a bot repeatedly "fixes" something
--     that never actually restarts.
--
-- Pure Lua: `step` is a function of (state, observations, config) with no engine
-- access and no hidden state, so every transition above is unit-tested directly.

local ALB = _G.AutoLootBots

ALB.interaction_fsm = ALB.interaction_fsm or {}
local FSM = ALB.interaction_fsm

FSM.STATE = {
	IDLE = "idle",
	RESERVED = "reserved",    -- the target is claimed for this bot
	NAVIGATE = "navigate",    -- walking to it
	ACQUIRE = "acquire",      -- arrived; settling before acting
	VALIDATE = "validate",    -- does it still need doing?
	BEGIN = "begin",          -- perform the interaction
	ACTIVE = "active",        -- interaction under way
	VERIFY = "verify",        -- did it actually take effect?
	COMPLETED = "completed",
	FAILED = "failed",
}
local S = FSM.STATE

FSM.DEFAULT_CFG = {
	nav_timeout = 8,        -- seconds to reach the target
	acquire_time = 0.5,     -- settle on arrival before acting
	acquire_timeout = 3,
	interact_timeout = 10,  -- seconds an interaction may take
	verify_timeout = 3,     -- seconds to observe the effect
	reach_timeout = 15,     -- CUMULATIVE budget for navigate+acquire+validate
}

-- States from which failover and the cumulative reach budget apply.
local WORKING = {
	[S.RESERVED] = true, [S.NAVIGATE] = true, [S.ACQUIRE] = true,
	[S.VALIDATE] = true, [S.BEGIN] = true, [S.ACTIVE] = true, [S.VERIFY] = true,
}

-- The phases the cumulative reach budget covers: the ones that can hand back and
-- forth when arrival flickers.
local REACHING = { [S.NAVIGATE] = true, [S.ACQUIRE] = true, [S.VALIDATE] = true }

function FSM.is_terminal(state)
	return state == S.COMPLETED or state == S.FAILED
end

function FSM.is_working(state)
	return WORKING[state] and true or false
end

-- Advance one step.
--
--   state  current state
--   obs    { bot_valid, reserved, target_exists, target_needs, can_navigate,
--            at_position, began, interaction_done, elapsed, reach_elapsed }
--          `elapsed` is time in the CURRENT state; `reach_elapsed` is time since
--          navigation began.
--   cfg    timeouts (DEFAULT_CFG shape); missing fields fall back to the defaults
--
-- Returns (next_state, reason). `reason` is nil on an ordinary advance and names
-- the cause on a terminal, which is what the driver records as telemetry -- a
-- failure you cannot name is a failure you cannot fix.
function FSM.step(state, obs, cfg)
	obs = obs or {}
	cfg = cfg or FSM.DEFAULT_CFG
	local function conf(key)
		local v = cfg[key]
		if v == nil then return FSM.DEFAULT_CFG[key] end
		return v
	end

	if FSM.is_terminal(state) then return state, nil end

	-- Property 1: failover from ANY working state, before anything else. Order
	-- matters only for which reason gets reported, and the bot is checked first
	-- because it is the one that makes every other observation meaningless.
	if WORKING[state] then
		if not obs.bot_valid then return S.FAILED, "bot_invalid" end
		if not obs.reserved then return S.FAILED, "lost_reservation" end
		if not obs.target_exists then return S.FAILED, "target_gone" end
	end

	-- Property 2: the cumulative budget. Deliberately checked before the per-phase
	-- clocks, because the case it exists for is precisely the one where those keep
	-- being reset by a transition.
	if REACHING[state] and (obs.reach_elapsed or 0) > conf("reach_timeout") then
		return S.FAILED, "reach_timeout"
	end

	local elapsed = obs.elapsed or 0

	if state == S.IDLE then
		if obs.reserved then return S.RESERVED, nil end
		return S.IDLE, nil
	end

	if state == S.RESERVED then
		-- Nothing to wait for: the driver issues the move on this transition.
		if not obs.can_navigate then return S.FAILED, "unreachable" end
		return S.NAVIGATE, nil
	end

	if state == S.NAVIGATE then
		if obs.at_position then return S.ACQUIRE, nil end
		if not obs.can_navigate then return S.FAILED, "unreachable" end
		if elapsed > conf("nav_timeout") then return S.FAILED, "nav_timeout" end
		return S.NAVIGATE, nil
	end

	if state == S.ACQUIRE then
		-- Losing the position mid-settle drops back to navigating; the cumulative
		-- budget above is what stops that becoming a loop.
		if not obs.at_position then return S.NAVIGATE, nil end
		if elapsed >= conf("acquire_time") then return S.VALIDATE, nil end
		if elapsed > conf("acquire_timeout") then return S.FAILED, "acquire_timeout" end
		return S.ACQUIRE, nil
	end

	if state == S.VALIDATE then
		-- Property 3: somebody may have dealt with it while the bot walked over.
		if not obs.target_needs then return S.COMPLETED, "already_done" end
		return S.BEGIN, nil
	end

	if state == S.BEGIN then
		if obs.began then return S.ACTIVE, nil end
		return S.FAILED, "begin_failed"
	end

	if state == S.ACTIVE then
		if obs.interaction_done then return S.VERIFY, nil end
		if elapsed > conf("interact_timeout") then return S.FAILED, "interact_timeout" end
		return S.ACTIVE, nil
	end

	if state == S.VERIFY then
		-- Property 4: the work counts as done when the TARGET says so.
		if not obs.target_needs then return S.COMPLETED, "verified" end
		if elapsed > conf("verify_timeout") then return S.FAILED, "not_verified" end
		return S.VERIFY, nil
	end

	-- An unrecognised state cannot be advanced safely; ending it releases the
	-- reservation rather than stranding the target.
	return S.FAILED, "invalid_state"
end

return FSM
