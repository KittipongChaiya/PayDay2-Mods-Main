-- Dynamic Negotiation System :: per-heist state
--
-- The only mutable state the mod owns. Three jobs:
--
--   1. SPENT LEVERAGE. Trading a hostage has to cost something, or a crew holding
--      a full room could stall assaults indefinitely. Each completed trade adds to
--      `spent`, which is subtracted from leverage and recovers linearly over
--      spend_recovery_s. Decay is resolved lazily at read time -- there is no timer
--      and nothing to tick.
--
--   2. THE PER-HEIST TIME BUDGET. Every second the delay levers actually add is
--      recorded here, so policy can refuse to add more once the ceiling is reached.
--
--   3. OVERRIDE OWNERSHIP. When a lever temporarily replaces a vanilla value it
--      parks the pristine copy here under a name. Restoration is then idempotent
--      and can be driven from any boundary -- which is what makes the tweak-data
--      bracket safe even if the engine throws inside it.
--
-- Nothing here is written to the save game: a session is rebuilt from live engine
-- state on load, and reset() runs on every simulation start.

local DNS = _G.DynamicNegotiation
local U = DNS.util

local S = {}
DNS.session = S

function S.reset()
	S._spend_amount = 0
	S._spend_t = 0
	S._overrides = {}
	S.total_extra_s = 0
	S.scale = 1
	return S
end

--============================================================================
-- spent leverage
--============================================================================

-- Outstanding spend at time `now`, after linear recovery. Clamped into [0,1]:
-- spend is measured in the same units as leverage, so it can never exceed all of it.
function S.spent(now, cfg)
	local amount = U.num(S._spend_amount, 0)
	if amount <= 0 then return 0 end

	local window = U.num(cfg and cfg.spend_recovery_s, 0)
	if window <= 0 then return U.clamp(amount, 0, 1) end

	-- A backwards clock (host time reset between heists) reads as zero elapsed
	-- rather than negative, which would otherwise inflate the outstanding spend.
	local elapsed = U.num(now, 0) - U.num(S._spend_t, 0)
	if elapsed < 0 then elapsed = 0 end

	local remaining = amount - (elapsed / window) * amount
	return U.clamp(remaining, 0, 1)
end

-- Record leverage spent on a completed trade. Adds to whatever is still
-- outstanding, so trading twice in quick succession costs twice.
--
-- `cfg` is passed in rather than snapshotted here: the caller already holds one,
-- and building a second copy of every setting per trade is pure waste.
function S.add_spend(amount, now, cfg)
	local add = U.num(amount, 0)
	if add <= 0 then return end

	if type(cfg) ~= "table" then
		cfg = DNS.config and DNS.config.snapshot() or nil
	end
	S._spend_amount = U.clamp(S.spent(now, cfg) + add, 0, 1)
	S._spend_t = U.num(now, 0)
end

--============================================================================
-- the per-heist time budget
--============================================================================

function S.add_extra(seconds)
	local s = U.num(seconds, 0)
	if s <= 0 then return end
	S.total_extra_s = U.num(S.total_extra_s, 0) + s
end

--============================================================================
-- override ownership
--============================================================================

-- Claim `name`, parking the pristine payload. A re-entrant claim keeps the
-- ORIGINAL payload: if a lever somehow runs twice before restoring, the second
-- claim must not overwrite the pristine copy with the already-modified one.
function S.own(name, payload)
	if type(name) ~= "string" then return false end
	S._overrides = S._overrides or {}
	if S._overrides[name] ~= nil then return false end
	S._overrides[name] = { payload = payload }
	return true
end

function S.is_owned(name)
	return type(name) == "string" and S._overrides ~= nil and S._overrides[name] ~= nil
end

-- Give up the claim and hand back the pristine payload. Returns nil when nothing
-- was owned, which is what makes every restore path idempotent.
function S.release(name)
	if not S.is_owned(name) then return nil end
	local payload = S._overrides[name].payload
	S._overrides[name] = nil
	return payload
end

--============================================================================
-- the view policy consumes
--============================================================================

function S.view()
	return {
		total_extra_s = U.num(S.total_extra_s, 0),
		trade_owned = S.is_owned("trade"),
		scale = U.clamp(S.scale, 0, 1),
	}
end

S.reset()
