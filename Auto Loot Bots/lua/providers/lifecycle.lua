-- Auto Loot Bots :: combat provider lifecycle (v5.7)
--
-- WHY A STATE MACHINE AND NOT A PRIORITY SORT. The first design simply ranked
-- registered providers and used the top one. That answers "who should own combat"
-- and nothing else, and every hard question here is one of the others: what
-- happens when a provider stops answering, when it throws from a callback, when it
-- comes back, when it comes back and immediately fails again, when the player
-- switches it off mid-heist, when the heist ends while it holds half the crew.
--
-- Answered as a ranking, each of those becomes an ad-hoc flag. Answered as a state
-- machine, each is a transition with a name and a defined exit -- and the property
-- that actually matters can be stated as an invariant: A PROVIDER THAT IS NOT
-- `active` OWNS NOTHING, so its capabilities are back with the built-in provider
-- within the same scan.
--
--   unavailable ──register+valid──▶ ready ──selected──▶ active
--        ▲                            ▲                   │
--        │                            │      ┌────────────┤ not selected
--        │                            │      │            │
--        │                            └──────┴─ probation │ disabled / yielded
--        │                                    ▲           ▼
--        │                                 recovering   suspended
--        │                                    ▲           │
--        │                                    └─ beats ───┤ silence / breach / strikes
--        │                                                ▼
--        │                                              failed
--        └──────────── unregister / heist end ──▶ retired ◀────────
--
-- RECOVERY IS ON PROBATION, deliberately. A provider that returns from `failed`
-- does not go straight back to owning combat: it must serve `probation_beats`
-- clean heartbeats first. Without that, a provider failing intermittently would
-- take and lose ownership every few seconds, and bots would flip between two
-- brains mid-fight -- worse than either brain alone.
--
-- FAILURE CHECKS COME FIRST in every state, before any promotion. A provider that
-- has gone silent must not be handed ownership on the same step that notices it,
-- whatever else is true.
--
-- Pure: `step` is a function of (state, observations, config) with no engine
-- access and no hidden state, exactly like interaction/fsm.lua, so every
-- transition above is unit-tested directly.

local ALB = _G.AutoLootBots

ALB.provider_lifecycle = ALB.provider_lifecycle or {}
local LC = ALB.provider_lifecycle

LC.STATE = {
	UNAVAILABLE = "unavailable", -- known about, not usable (not registered yet)
	READY       = "ready",       -- registered, healthy, eligible to own capabilities
	ACTIVE      = "active",      -- owns at least one capability right now
	SUSPENDED   = "suspended",   -- temporarily not owning; still registered, still beating
	FAILED      = "failed",      -- silent, throwing or in breach; owns nothing
	RECOVERING  = "recovering",  -- beating again, serving out its probation
	RETIRED     = "retired",     -- terminal for this session
}
local S = LC.STATE

LC.DEFAULT_CFG = {
	probation_beats = 3,   -- clean beats required to leave RECOVERING
	max_strikes = 3,       -- consecutive throwing callbacks before FAILED
}

-- States in which a provider is registered and expected to be beating.
local LIVE = {
	[S.READY] = true, [S.ACTIVE] = true, [S.SUSPENDED] = true, [S.RECOVERING] = true,
}

function LC.is_terminal(state) return state == S.RETIRED end

-- Only `active` owns anything. Every other state means the built-in provider has
-- the capabilities back.
function LC.owns_capabilities(state) return state == S.ACTIVE end

-- Is this provider still in the running -- registered, not failed, not retired?
function LC.is_live(state) return LIVE[state] and true or false end

-- Advance one step.
--
--   state  current state
--   obs    { registered, contract_valid, heartbeat_fresh, enabled, selected,
--            violated, strikes, clean_beats, retiring }
--   cfg    { probation_beats, max_strikes }; missing fields fall back to defaults
--
-- Returns (next_state, reason). `reason` is nil on an ordinary advance and names
-- the cause on anything a human would want explained -- a failure you cannot name
-- is a failure you cannot fix.
function LC.step(state, obs, cfg)
	obs = obs or {}
	cfg = cfg or LC.DEFAULT_CFG
	local function conf(key)
		local v = cfg[key]
		if v == nil then return LC.DEFAULT_CFG[key] end
		return v
	end

	if state == S.RETIRED then return S.RETIRED, nil end

	-- Retirement wins over everything: the provider asked to leave, or the heist
	-- ended. There is nothing left to recover into.
	if obs.retiring then return S.RETIRED, "retired" end

	-- Losing the registration is not a failure, it is an absence -- and the
	-- distinction matters, because `failed` is a state a provider can recover from
	-- by beating, while `unavailable` requires it to register again.
	if not obs.registered then
		if state == S.UNAVAILABLE then return S.UNAVAILABLE, nil end
		return S.UNAVAILABLE, "unregistered"
	end

	if state == S.UNAVAILABLE then
		if not obs.contract_valid then return S.UNAVAILABLE, nil end
		if not obs.heartbeat_fresh then return S.UNAVAILABLE, nil end
		return S.READY, "registered"
	end

	-- Failure checks, applied identically in every live state and BEFORE any
	-- promotion. Order determines only which reason is reported; silence is checked
	-- first because it is the one that makes every other observation meaningless.
	if LIVE[state] then
		if not obs.heartbeat_fresh then return S.FAILED, "heartbeat_timeout" end
		if obs.violated then return S.FAILED, "contract_violation" end
		if (obs.strikes or 0) >= conf("max_strikes") then return S.FAILED, "callback_strikes" end
		if not obs.contract_valid then return S.FAILED, "contract_invalid" end
	end

	if state == S.READY then
		if obs.enabled == false then return S.SUSPENDED, "disabled" end
		if obs.selected then return S.ACTIVE, "selected" end
		return S.READY, nil
	end

	if state == S.ACTIVE then
		if obs.enabled == false then return S.SUSPENDED, "disabled" end
		-- Losing the selection is ordinary: a higher-priority provider registered,
		-- or every capability this one served was claimed by somebody else.
		if not obs.selected then return S.READY, "deselected" end
		return S.ACTIVE, nil
	end

	if state == S.SUSPENDED then
		-- Still registered and still beating (checked above), so re-enabling is
		-- immediate: this state is a pause, not a fault, and nothing needs proving.
		if obs.enabled == false then return S.SUSPENDED, nil end
		return S.READY, "re-enabled"
	end

	if state == S.FAILED then
		-- A failed provider is only readmitted once it is demonstrably healthy
		-- again, and even then only as far as probation.
		if obs.heartbeat_fresh and not obs.violated and (obs.strikes or 0) == 0 then
			return S.RECOVERING, "responding again"
		end
		return S.FAILED, nil
	end

	if state == S.RECOVERING then
		if (obs.clean_beats or 0) >= conf("probation_beats") then
			return S.READY, "probation served"
		end
		return S.RECOVERING, nil
	end

	-- An unrecognised state cannot be advanced safely. Failing rather than guessing
	-- means the provider owns nothing until it proves itself, which is the safe
	-- direction: the built-in behaviour is always there to fall back on.
	return S.FAILED, "invalid_state"
end

return LC
