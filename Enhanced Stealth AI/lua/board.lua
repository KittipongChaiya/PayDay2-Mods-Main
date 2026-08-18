-- Enhanced Stealth AI -- the Anomaly Board (E1).
--
-- A host-side, in-memory registry of credible anomalies. NEVER serialised.
--
-- STRUCTURAL ANTI-TRACKING GUARANTEE (plan r2 §3.1 rule 3): a record holds only
-- flat scalars. There is no unit reference, no observed-party key, and no field
-- that is ever refreshed after filing. Downstream code therefore CANNOT follow a
-- target, even by mistake. Enforced by Fairness.assert_record_clean().
--
-- Engine-free: the caller supplies `t`. No TimerManager, no managers, no Vector3.

local ESAI = _G.EnhancedStealthAI
local Profiles = ESAI.Profiles
local Fairness = ESAI.Fairness
local Log = ESAI.Log

local Board = {}

ESAI.Board = Board

Board.STATE_PENDING = "pending"
Board.STATE_DISPATCHED = "dispatched"
Board.STATE_SPENT = "spent"

Board._records = {}
Board._next_id = 1
Board._armed = false
Board._last_sweep_t = 0

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Board:reset()
	self._records = {}
	self._next_id = 1
	self._last_sweep_t = 0
end

-- Armed only while stealth is live. H7 arms on whisper mode, H8 disarms on alarm.
function Board:arm()
	self._armed = true

	self:reset()

	Log:info("board armed")
end

function Board:disarm()
	local n = #self._records

	self._armed = false

	self:reset()

	if n > 0 then
		Log:info("board disarmed, discarded %d record(s)", n)
	end
end

function Board:is_armed()
	return self._armed
end

function Board:count()
	return #self._records
end

function Board:records()
	return self._records
end

-- ---------------------------------------------------------------------------
-- Filing
-- ---------------------------------------------------------------------------

function Board:find_by_nav_seg(nav_seg)
	for _, r in ipairs(self._records) do
		if r.nav_seg == nav_seg and r.state ~= Board.STATE_SPENT then
			return r
		end
	end

	return nil
end

function Board:_evict_if_full()
	local cap = Profiles.SHARED.board_capacity

	if #self._records < cap then
		return true
	end

	-- Drop the oldest record that has not been dispatched. Never evict a
	-- dispatched one: a guard is already walking to it.
	local victim_i, victim_t

	for i, r in ipairs(self._records) do
		if r.state == Board.STATE_PENDING and (not victim_t or r.filed_t < victim_t) then
			victim_i, victim_t = i, r.filed_t
		end
	end

	if not victim_i then
		Log:debug("board full and every record is in flight; dropping new anomaly")

		return false
	end

	table.remove(self._records, victim_i)

	return true
end

-- Files an anomaly.
--
--   source       one of Fairness.LEGAL_SOURCES
--   x, y, z      the FROZEN evidence position, as plain numbers
--   nav_seg      resolved once, by the caller, from that frozen position
--   observer_key unit key of the OBSERVER (a guard or camera), never the observed
--   t            game time
--
-- Returns the record on success, or nil plus a reason.
function Board:file(source, x, y, z, nav_seg, observer_key, t)
	if not self._armed then
		return nil, "board not armed"
	end

	if not Fairness.admit(source) then
		Log:warn("rejected anomaly from illegal source '%s'", tostring(source))

		return nil, "illegal source"
	end

	if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
		return nil, "position is not numeric"
	end

	if type(nav_seg) ~= "number" then
		return nil, "nav_seg is not numeric"
	end

	local profile = ESAI.Config:profile()

	-- Dedupe by nav_seg: a camera and a guard witnessing the same event produce
	-- ONE investigation, not two.
	local existing = self:find_by_nav_seg(nav_seg)

	if existing then
		existing.filed_t = t
		existing.credibility = math.min(existing.credibility + 1, 5)

		-- A refreshed anomaly may earn another look, up to the profile's cap.
		if existing.state == Board.STATE_DISPATCHED and existing.dispatch_count <= profile.reinvestigate_max then
			existing.state = Board.STATE_PENDING
			existing.assigned_key = nil
			existing.so_id = nil

			Log:debug("anomaly %d refreshed and re-queued (pass %d)", existing.id, existing.dispatch_count + 1)
		else
			Log:debug("anomaly %d refreshed, credibility %d", existing.id, existing.credibility)
		end

		return nil, "deduped"
	end

	if not self:_evict_if_full() then
		return nil, "board full"
	end

	local record = {
		id = self._next_id,
		source = source,
		pos_x = x,
		pos_y = y,
		pos_z = z,
		nav_seg = nav_seg,
		observer_key = observer_key and tostring(observer_key) or "",
		filed_t = t,
		credibility = 1,
		state = Board.STATE_PENDING,
		dispatch_count = 0,
		dispatch_t = 0,
		dwell_until = 0,
		assigned_key = "",
		so_id = ""
	}

	-- Belt and braces: the guarantee is worth a check on every single write.
	local clean, err = Fairness.assert_record_clean(record)

	if not clean then
		Log:warn("refusing to file a record that violates the anti-tracking guarantee: %s", tostring(err))

		return nil, "unclean record"
	end

	self._next_id = self._next_id + 1

	table.insert(self._records, record)

	Log:info("anomaly %d filed from %s at seg %d", record.id, source, nav_seg)

	return record
end

-- ---------------------------------------------------------------------------
-- Sweep
-- ---------------------------------------------------------------------------

-- Expires stale records and returns how many were removed. Staleness beats
-- accuracy on purpose (plan r2 §3.1 rule 4): the anomaly dies on its own clock
-- no matter where the player went.
function Board:sweep(t)
	local profile = ESAI.Config:profile()
	local lifetime = profile.anomaly_lifetime
	local removed = 0
	local i = 1

	while i <= #self._records do
		local r = self._records[i]
		local expired = lifetime < t - r.filed_t
		local spent = r.state == Board.STATE_SPENT

		-- A dispatched record also times out if the guard never arrived.
		local stuck = r.state == Board.STATE_DISPATCHED and Profiles.SHARED.dispatch_timeout < t - r.dispatch_t

		if expired or spent or stuck then
			table.remove(self._records, i)

			removed = removed + 1

			if stuck then
				Log:debug("anomaly %d dropped: dispatch timed out", r.id)
			end
		else
			i = i + 1
		end
	end

	self._last_sweep_t = t

	return removed
end

-- ---------------------------------------------------------------------------
-- Dispatch queries
-- ---------------------------------------------------------------------------

function Board:active_count()
	local n = 0

	for _, r in ipairs(self._records) do
		if r.state == Board.STATE_DISPATCHED then
			n = n + 1
		end
	end

	return n
end

function Board:can_dispatch()
	return self:active_count() < ESAI.Config:profile().max_concurrent
end

-- The next record that has waited out its dispatch delay. Highest credibility
-- first, then oldest.
function Board:next_dispatchable(t)
	local profile = ESAI.Config:profile()
	local best

	for _, r in ipairs(self._records) do
		if r.state == Board.STATE_PENDING and profile.dispatch_delay <= t - r.filed_t then
			if not best or best.credibility < r.credibility or best.credibility == r.credibility and r.filed_t < best.filed_t then
				best = r
			end
		end
	end

	return best
end

function Board:mark_dispatched(record, so_id, t)
	record.state = Board.STATE_DISPATCHED
	record.so_id = tostring(so_id)
	record.dispatch_t = t
	record.dispatch_count = record.dispatch_count + 1
end

function Board:mark_assigned(record, unit_key, t)
	record.assigned_key = tostring(unit_key)
	record.dwell_until = t + ESAI.Config:profile().investigate_dwell
end

function Board:mark_spent(record)
	record.state = Board.STATE_SPENT
end

function Board:find_by_so_id(so_id)
	for _, r in ipairs(self._records) do
		if r.so_id == so_id then
			return r
		end
	end

	return nil
end

function Board:find_by_assigned_key(unit_key)
	local key = tostring(unit_key)

	for _, r in ipairs(self._records) do
		if r.assigned_key == key then
			return r
		end
	end

	return nil
end
