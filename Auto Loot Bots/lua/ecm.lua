-- Auto Loot Bots :: ECM coverage / chaining core (v4)
--
-- Pure scheduling helpers for keeping stealth ECM coverage continuous. Given the
-- expiry times of the ECMs currently active, decide whether a bot should place
-- another: place when coverage is absent or about to lapse (within a renew lead),
-- but not while plenty of coverage remains and not once a small cap is reached --
-- so jammers chain seamlessly instead of stacking redundant, wasted duration.
--
-- Plain library (no state, no engine), like ALB.survival/ALB.staging, so the policy
-- is fully unit-tested; managers/ecm.lua supplies the live expiries and performs
-- the feature-detected spawn.

local ALB = _G.AutoLootBots

ALB.ecm = ALB.ecm or {}
local E = ALB.ecm

-- How many of `expiries` are still active at `now`.
function E.active_count(expiries, now)
	local n = 0
	for i = 1, #expiries do
		if expiries[i] > now then n = n + 1 end
	end
	return n
end

-- The latest time coverage extends to (the max future expiry), or `now` when there
-- is no active ECM.
function E.covered_until(expiries, now)
	local covered = now
	for i = 1, #expiries do
		local e = expiries[i]
		if e > now and e > covered then covered = e end
	end
	return covered
end

-- Should a bot place a new ECM now? Yes when coverage is absent or lapses within
-- opts.lead seconds AND fewer than opts.max_active jammers are up (so we chain but
-- never stack redundant overlap). Deterministic; no engine access.
function E.should_place(expiries, now, opts)
	opts = opts or {}
	local max_active = opts.max_active or 2
	local lead = opts.lead or 5
	if E.active_count(expiries, now) >= max_active then return false end
	return (E.covered_until(expiries, now) - now) <= lead
end
