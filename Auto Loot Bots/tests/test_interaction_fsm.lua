-- Auto Loot Bots :: unit tests for the interaction state machine (v5 execution)
--
-- `step` is a pure function of (state, observations, config), so every transition
-- is exercised directly rather than inferred from a live drill. The tests are
-- grouped by the four properties the state machine exists to provide: failover
-- from anywhere, bounded phases plus one cumulative bound, re-checking the work
-- before doing it, and verifying the effect instead of assuming it.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("interaction/fsm.lua")
	return _G.AutoLootBots.interaction_fsm
end

-- Healthy observations: everything the machine needs is fine. Tests override
-- only the field under examination, so a transition can never pass by accident
-- because some unrelated observation happened to be falsy.
local function obs(over)
	local o = {
		bot_valid = true, reserved = true, target_exists = true,
		target_needs = true, can_navigate = true, at_position = false,
		began = true, interaction_done = false,
		elapsed = 0, reach_elapsed = 0,
	}
	for k, v in pairs(over or {}) do o[k] = v end
	return o
end

--== the happy path ==========================================================

T.test("a complete run reaches COMPLETED through every phase in order", function()
	local FSM = load()
	local S = FSM.STATE
	local seen = {}
	local state = S.IDLE
	local steps = {
		obs(),                                        -- idle -> reserved
		obs(),                                        -- reserved -> navigate
		obs({ at_position = true }),                  -- navigate -> acquire
		obs({ at_position = true, elapsed = 1 }),     -- acquire -> validate
		obs(),                                        -- validate -> begin
		obs({ began = true }),                        -- begin -> active
		obs({ interaction_done = true }),             -- active -> verify
		obs({ target_needs = false }),                -- verify -> completed
	}
	for _, o in ipairs(steps) do
		state = FSM.step(state, o)
		seen[#seen + 1] = state
	end
	T.eq(table.concat(seen, ","),
		"reserved,navigate,acquire,validate,begin,active,verify,completed")
end)

T.test("an unreserved instance waits in IDLE rather than starting", function()
	local FSM = load()
	T.eq(FSM.step(FSM.STATE.IDLE, obs({ reserved = false })), FSM.STATE.IDLE)
end)

T.test("a terminal state never moves again", function()
	local FSM = load()
	local S = FSM.STATE
	T.eq(FSM.step(S.COMPLETED, obs({ bot_valid = false })), S.COMPLETED)
	T.eq(FSM.step(S.FAILED, obs()), S.FAILED)
	T.truthy(FSM.is_terminal(S.COMPLETED))
	T.truthy(FSM.is_terminal(S.FAILED))
	T.falsy(FSM.is_terminal(S.ACTIVE))
end)

--== property 1: failover from ANY working state =============================

local WORKING = { "reserved", "navigate", "acquire", "validate", "begin", "active", "verify" }

T.test("losing the bot fails from every working state", function()
	local FSM = load()
	for _, state in ipairs(WORKING) do
		local next_state, reason = FSM.step(state, obs({ bot_valid = false }))
		T.eq(next_state, FSM.STATE.FAILED, "state " .. state .. " did not fail over")
		T.eq(reason, "bot_invalid")
	end
end)

T.test("losing the reservation fails from every working state", function()
	-- The important one: a target another bot has taken must be released within a
	-- scan, not at the next timeout.
	local FSM = load()
	for _, state in ipairs(WORKING) do
		local next_state, reason = FSM.step(state, obs({ reserved = false }))
		T.eq(next_state, FSM.STATE.FAILED, "state " .. state .. " kept a lost claim")
		T.eq(reason, "lost_reservation")
	end
end)

T.test("losing the target fails from every working state", function()
	local FSM = load()
	for _, state in ipairs(WORKING) do
		local next_state, reason = FSM.step(state, obs({ target_exists = false }))
		T.eq(next_state, FSM.STATE.FAILED, "state " .. state .. " chased a dead target")
		T.eq(reason, "target_gone")
	end
end)

T.test("failover outranks a phase timeout, so the reason names the real cause", function()
	local FSM = load()
	local _, reason = FSM.step(FSM.STATE.NAVIGATE,
		obs({ bot_valid = false, elapsed = 999 }))
	T.eq(reason, "bot_invalid", "a downed bot is not a navigation timeout")
end)

--== property 2: per-phase bounds, plus one cumulative =======================

T.test("navigation is bounded", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.NAVIGATE, obs({ elapsed = 9 }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "nav_timeout")
end)

T.test("an unreachable target fails immediately rather than waiting out the clock", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.NAVIGATE, obs({ can_navigate = false }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "unreachable")
end)

T.test("a target that cannot be reached at all is refused at reservation", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.RESERVED, obs({ can_navigate = false }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "unreachable")
end)

T.test("the interaction is bounded", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.ACTIVE, obs({ elapsed = 11 }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "interact_timeout")
end)

T.test("arrival flicker hands back to navigating instead of stalling", function()
	local FSM = load()
	T.eq(FSM.step(FSM.STATE.ACQUIRE, obs({ at_position = false })), FSM.STATE.NAVIGATE)
end)

T.test("the cumulative budget stops navigate/acquire oscillating forever", function()
	-- THE bug this bound exists for. A bot hovering at the edge of the arrival
	-- radius flips between NAVIGATE and ACQUIRE, and each flip resets the
	-- per-phase clock -- so per-phase timeouts alone can never fire.
	local FSM = load()
	local S = FSM.STATE
	local state = S.NAVIGATE
	local reach = 0
	local flips = 0
	for i = 1, 200 do
		reach = reach + 0.4
		-- elapsed stays tiny, exactly as it would when the state keeps changing
		local at = (i % 2 == 0)
		local reason
		state, reason = FSM.step(state, obs({ at_position = at, elapsed = 0.4,
			reach_elapsed = reach }))
		if FSM.is_terminal(state) then
			T.eq(reason, "reach_timeout")
			T.truthy(reach <= 16, "the cumulative bound fired late, at " .. reach)
			flips = i
			break
		end
	end
	T.truthy(flips > 0, "the oscillation never terminated")
end)

T.test("the cumulative budget does not apply once the interaction has begun", function()
	-- A long interaction is not a long walk; only the reaching phases share it.
	local FSM = load()
	T.eq(FSM.step(FSM.STATE.ACTIVE, obs({ reach_elapsed = 9999 })), FSM.STATE.ACTIVE)
	T.eq(FSM.step(FSM.STATE.VERIFY, obs({ reach_elapsed = 9999, target_needs = false })),
		FSM.STATE.COMPLETED)
end)

T.test("acquire settles for its configured time before validating", function()
	local FSM = load()
	local S = FSM.STATE
	T.eq(FSM.step(S.ACQUIRE, obs({ at_position = true, elapsed = 0.1 })), S.ACQUIRE)
	T.eq(FSM.step(S.ACQUIRE, obs({ at_position = true, elapsed = 0.6 })), S.VALIDATE)
end)

T.test("timeouts are configurable per definition", function()
	local FSM = load()
	local cfg = { nav_timeout = 60 }
	T.eq(FSM.step(FSM.STATE.NAVIGATE, obs({ elapsed = 30 }), cfg), FSM.STATE.NAVIGATE)
	-- ...and an unspecified field still falls back to the default
	local state, reason = FSM.step(FSM.STATE.ACTIVE, obs({ elapsed = 30 }), cfg)
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "interact_timeout")
end)

--== property 3: re-check the work before doing it ===========================

T.test("a target somebody else already fixed completes without interacting", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.VALIDATE, obs({ target_needs = false }))
	T.eq(state, FSM.STATE.COMPLETED)
	T.eq(reason, "already_done", "walking over is not wasted -- but acting would be")
end)

T.test("a target that still needs work proceeds to the interaction", function()
	local FSM = load()
	T.eq(FSM.step(FSM.STATE.VALIDATE, obs({ target_needs = true })), FSM.STATE.BEGIN)
end)

--== property 4: verify the effect, do not assume it =========================

T.test("an interaction that reports failure ends the instance at once", function()
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.BEGIN, obs({ began = false }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "begin_failed")
end)

T.test("an interaction whose effect never lands is a failure, not a success", function()
	-- The bug this catches: calling the function is not the same as it working,
	-- and a bot that believes otherwise "fixes" the same drill forever.
	local FSM = load()
	local state, reason = FSM.step(FSM.STATE.VERIFY,
		obs({ target_needs = true, elapsed = 4 }))
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "not_verified")
end)

T.test("verification waits within its budget before giving up", function()
	local FSM = load()
	T.eq(FSM.step(FSM.STATE.VERIFY, obs({ target_needs = true, elapsed = 1 })),
		FSM.STATE.VERIFY)
end)

--== defensive ===============================================================

T.test("an unrecognised state fails rather than stranding the target", function()
	local FSM = load()
	local state, reason = FSM.step("nonsense", obs())
	T.eq(state, FSM.STATE.FAILED)
	T.eq(reason, "invalid_state")
end)

T.test("step tolerates absent observations and config", function()
	local FSM = load()
	local ok = pcall(function() return FSM.step(FSM.STATE.NAVIGATE, nil, nil) end)
	T.truthy(ok)
end)

T.test("every reported reason is a stable string", function()
	-- The driver records these as telemetry and the debug dump prints them, so a
	-- nil or a number here would make a failure unattributable.
	local FSM = load()
	local cases = {
		{ FSM.STATE.NAVIGATE, obs({ bot_valid = false }) },
		{ FSM.STATE.NAVIGATE, obs({ reserved = false }) },
		{ FSM.STATE.NAVIGATE, obs({ target_exists = false }) },
		{ FSM.STATE.NAVIGATE, obs({ can_navigate = false }) },
		{ FSM.STATE.NAVIGATE, obs({ elapsed = 99 }) },
		{ FSM.STATE.NAVIGATE, obs({ reach_elapsed = 99 }) },
		{ FSM.STATE.BEGIN, obs({ began = false }) },
		{ FSM.STATE.ACTIVE, obs({ elapsed = 99 }) },
		{ FSM.STATE.VERIFY, obs({ elapsed = 99 }) },
		{ FSM.STATE.VALIDATE, obs({ target_needs = false }) },
	}
	for _, case in ipairs(cases) do
		local state, reason = FSM.step(case[1], case[2])
		T.truthy(FSM.is_terminal(state))
		T.eq(type(reason), "string", "a terminal must name its cause")
		T.truthy(#reason > 0)
	end
end)
