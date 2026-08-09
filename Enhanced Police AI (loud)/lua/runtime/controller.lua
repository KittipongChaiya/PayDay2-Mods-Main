-- Enhanced Police AI :: the gate, the cycle, the budget and the fuse
--
-- Every hook body funnels through here, and the first thing any of them meets is
-- the gate. The gate is the mod's central promise made executable: unless an
-- assault is actively being pressed, on this machine, with the mod switched on and
-- nothing faulted, no other module is even reached -- so there is no path by which
-- a stealth heist, a control phase or a client can be touched.
--
-- Order matters. The cheapest and most absolute conditions are checked first, so
-- the common dormant case costs a handful of comparisons on the AI tick.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util
local S = EPA.session

local CT = {}
EPA.controller = CT

-- The only two phases in which an assault is actually being pressed. Anticipation
-- is the stand-off before it and fade is the withdrawal after it; both are vanilla
-- pacing that the mod deliberately does not touch.
CT.ACTIVE_PHASES = {
	build = true,
	sustain = true,
}

local function shut(reason)
	S.active = false
	S.gate_reason = reason
	return false, reason
end

-- Returns ok, reason. `reason` is always a human-readable string, because it is
-- what the selftest prints and what a debug log line carries; a bare false gives a
-- user reporting "the mod does nothing" no way to find out why.
function CT.gate(state)
	if EPA.config.get("enabled") == false then
		return shut("switched off")
	end

	-- Host authority. A client's director state is a husk, and anything written
	-- there would desync rather than help.
	local network = rawget(_G, "Network")
	if network and U.call(network, "is_server") == false then
		return shut("client")
	end

	if S.is_fused("cycle") then
		return shut("fuse blown earlier this session")
	end

	if type(state) ~= "table" then
		return shut("no AI director")
	end

	if state._ai_enabled == false then
		return shut("AI disabled")
	end

	-- Stealth. Checked explicitly rather than inferred from the assault task,
	-- because a stealth heist can carry a stale task table.
	if U.call(state, "whisper_mode") then
		return shut("stealth")
	end

	if not state._enemy_weapons_hot then
		return shut("not loud")
	end

	local task = U.get(state, "_task_data", "assault")
	if type(task) ~= "table" or not task.active then
		return shut("no active assault")
	end

	local phase = task.phase
	if not CT.ACTIVE_PHASES[phase] then
		return shut("phase: " .. tostring(phase))
	end

	S.active = true
	S.phase = phase
	S.gate_reason = "assault " .. tostring(phase)
	return true, S.gate_reason
end

--============================================================================
-- The cycle
--============================================================================
-- One pass of analysis, decision and application, run from the hook on the AI
-- director's own tick. Every stage is guarded independently: a stage that throws
-- is recorded against its own fuse and aborts this cycle only, and a stage whose
-- fuse has blown is not attempted again for the rest of the heist.
--
-- Nothing here can raise. These bodies execute inside GroupAIStateBesiege, so an
-- error escaping is a crash in the middle of an assault.

-- Run one stage under its own fuse. Returns ok, value.
local function stage(name, fn, ...)
	if S.is_fused(name) then return false, nil end

	local ok, value = U.try(fn, ...)
	if not ok then
		S.note_fault(name)
		return false, nil
	end
	S.note_success(name)
	return true, value
end

-- Called when the gate closes after having been open. Everything the mod can put
-- back is put back here; everything else is a field vanilla recomputes.
function CT.stand_down()
	if not S.was_active then return false end
	S.was_active = false
	U.try(EPA.shaping.restore, S)
	EPA.log:debug("stood down: %s", tostring(S.gate_reason))
	return true
end

-- The cheap tick. Runs on every director pass, including passes with no assault
-- at all, which is how the mod notices an assault has ended and stands down.
function CT.tick(state)
	local open, reason = CT.gate(state)
	if not open then CT.stand_down() end
	return open, reason
end

function CT.cycle(state)
	local open, reason = CT.gate(state)
	if not open then
		CT.stand_down()
		return { ran = false, reason = reason }
	end
	S.was_active = true

	S.begin_cycle(U.num(state._t, 0))

	local ok, snap = stage("snapshot", EPA.snapshot.capture, state)
	if not ok or type(snap) ~= "table" then
		return { ran = false, reason = "snapshot unavailable", fault = true }
	end

	-- Track squad strength every cycle so withdrawal decisions are based on what a
	-- squad has lost, not on how big it happens to be right now. Squads that are
	-- gone are forgotten in the same pass: without it the table grows for the whole
	-- heist, holding an entry per group id ever spawned.
	local seen = {}
	for _, id in ipairs(snap.group_order) do
		seen[id] = true
		S.note_strength(id, snap.groups[id].unit_count)
	end
	for _, id in ipairs(U.keys_sorted(S.attrition)) do
		if not seen[id] then S.forget_group(id) end
	end

	local tier = EPA.budget.tier(snap, EPA.config)
	if tier == EPA.budget.TIER.VANILLA then
		EPA.log:debug("standing down this cycle: %d squads is past the budget",
			U.num(snap.counts.groups_total, 0))
		return { ran = false, reason = "over budget", tier = tier }
	end
	local config = EPA.budget.degrade(EPA.config, tier)

	local plan_ok, plan = stage("plan", EPA.plan.build, snap, S, config)
	if not plan_ok or type(plan) ~= "table" then
		return { ran = false, reason = "no plan", fault = true, tier = tier }
	end

	local apply_ok, report = stage("shaping", EPA.shaping.apply, plan, state, S)
	if not apply_ok then
		return { ran = false, reason = "not applied", fault = true, tier = tier, plan = plan }
	end

	if EPA.log.level >= EPA.log.LEVEL.debug then
		EPA.log:debug("%s", EPA.plan.summary(plan))
	end

	return { ran = true, tier = tier, plan = plan, report = report or { writes = 0 } }
end

--============================================================================
-- Lifecycle
--============================================================================

function CT.on_assault_begin(state)
	local number = U.num(U.get(state, "_assault_number"), nil)
	S.begin_assault(number)
	EPA.log:debug("assault %s begins", tostring(S.assault_number))
end

function CT.on_session_start()
	S.reset_session()
	EPA.log:info("session started (v%s)", tostring(EPA.VERSION))
end

function CT.on_session_end()
	U.try(EPA.shaping.restore, S)
	S.reset_session()
end

return CT
