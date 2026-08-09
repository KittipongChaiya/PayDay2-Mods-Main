-- Enhanced Police AI :: per-heist and per-assault state
--
-- Everything the mod remembers between hook calls lives here, and all of it is
-- scoped deliberately:
--
--   * per cycle   -- the manoeuvre ledger. Every AI tick plans from scratch, so a
--                    stale assignment can never keep a squad pinned.
--   * per assault -- adaptation and its outcome history. Each assault is judged on
--                    its own, so a bad first wave does not haunt the fifth.
--   * per heist   -- squad attrition and the fault fuses. A blown fuse is a
--                    property of this play session, not of one assault.
--
-- Nothing here is persisted and nothing crosses a heist boundary; there is no save
-- data of any kind.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local S = {}
EPA.session = S

-- Consecutive faults in one subsystem before it is disabled for the session. Two
-- is deliberate: one fault is a fluke worth surviving, two in a row is a fault
-- that will repeat every cycle for the rest of the heist.
S.FAULT_LIMIT = 2

-- Adaptation was removed after the audit. Its only outcome signal was
-- objective.moving_out, which groupaistatebesiege.lua:2952 sets for ANY objective
-- carrying an area -- so it read "success" every time, saturated within two
-- cycles, and amounted to a constant aggression offset dressed up as feedback.
-- config.aggression already expresses that, honestly and under user control.

-- Wipe everything. Called on heist start and heist end, so neither the previous
-- heist's squads nor its blown fuses can influence this one.
function S.reset_session()
	S.active = false
	S.gate_reason = "no session"
	S.assault_number = 0
	S.phase = nil
	S.cycle = 0
	S.cycle_t = 0
	S.attrition = {}
	S.faults = {}
	S.fused = {}
	S.grenade_window_t = nil
end

-- A new assault. Adaptation and the ledger start clean; attrition and fuses do
-- not, because a squad shot to pieces in the last wave is still shot to pieces.
function S.begin_assault(number)
	S.assault_number = U.num(number, S.assault_number + 1)
	S.grenade_window_t = nil
end

function S.begin_cycle(t)
	S.cycle = S.cycle + 1
	S.cycle_t = U.num(t, S.cycle_t)
	return S.cycle
end

--============================================================================
-- Squad attrition
--============================================================================
-- The denominator is the strength a squad was first seen at, so "spent" means
-- "has lost most of what it arrived with" rather than "is smaller than average".

function S.note_strength(group_id, count)
	if group_id == nil then return end
	count = U.num(count, 0)

	local entry = S.attrition[group_id]
	if not entry then
		entry = { initial = math.max(count, 1), current = count }
		S.attrition[group_id] = entry
	else
		entry.current = count
		-- A squad can be reinforced past its first sighting; that raises the
		-- denominator so the ratio stays a fraction of what it now has.
		if count > entry.initial then entry.initial = count end
	end
	return entry
end

function S.strength_ratio(group_id)
	local entry = S.attrition[group_id]
	if not entry or entry.initial <= 0 then return 1 end
	return U.clamp(entry.current / entry.initial, 0, 1)
end

function S.forget_group(group_id)
	if group_id == nil then return end
	S.attrition[group_id] = nil
end

--============================================================================
-- Fault fuse
--============================================================================
-- A subsystem that throws twice in a row is disabled for the rest of the heist.
-- The alternative -- retrying every cycle -- turns one bug into a log flood and a
-- frame-time problem, and the vanilla fallback is always correct.

function S.note_fault(subsystem)
	local n = (S.faults[subsystem] or 0) + 1
	S.faults[subsystem] = n
	if n >= S.FAULT_LIMIT and not S.fused[subsystem] then
		S.fused[subsystem] = true
		EPA.log:err("%s faulted %d times in a row; disabled for this session", tostring(subsystem), n)
	end
	return n
end

function S.note_success(subsystem)
	S.faults[subsystem] = 0
end

function S.is_fused(subsystem)
	return S.fused[subsystem] == true
end

S.reset_session()

return S
