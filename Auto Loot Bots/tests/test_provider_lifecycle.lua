-- Auto Loot Bots :: unit tests for the provider lifecycle and contract (v5.7)
--
-- The invariant everything else rests on: a provider that is not `active` owns
-- nothing, so its capabilities are back with the built-in provider. Every path
-- into and out of `active` is therefore worth a test, and so is every reason
-- string -- a failure nobody can name is a failure nobody can fix.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	return _G.AutoLootBots
end

-- A healthy, registered, selected provider. Tests override one field at a time so
-- each assertion isolates a single transition.
local function healthy(over)
	local obs = {
		registered = true, contract_valid = true, heartbeat_fresh = true,
		enabled = true, selected = true, violated = false,
		strikes = 0, clean_beats = 0, retiring = false,
	}
	for k, v in pairs(over or {}) do obs[k] = v end
	return obs
end

local function valid_def(over)
	local def = {
		id = "test_provider", name = "Test Provider", api_version = 1,
		capabilities = { "engage" },
	}
	for k, v in pairs(over or {}) do def[k] = v end
	return def
end

--============================================================================
-- the contract vocabulary
--============================================================================

T.test("the capability vocabulary is closed", function()
	local ALB = load()
	local CT = ALB.provider_contract
	T.truthy(CT.is_capability("engage"))
	T.truthy(CT.is_capability("retreat"))
	T.falsy(CT.is_capability("teleport"))
	T.falsy(CT.is_capability(""))
	T.falsy(CT.is_capability(nil))
	T.falsy(CT.is_capability(42))
end)

T.test("Auto Loot Bots can serve survival and the core combat capabilities, but not the rest", function()
	-- This table IS the boundary. v5.8: the Crew Combat Brain covers the core
	-- three below; if a Phase-3 capability ever gains alb_can_serve = true, the
	-- brain has grown a new skill and this test should grow to match it.
	local ALB = load()
	local CT = ALB.provider_contract
	for _, name in ipairs({ "engage", "target_selection", "advanced_positioning" }) do
		T.truthy(CT.alb_can_serve(name), name .. " is served by the Crew Combat Brain")
	end
	for _, name in ipairs({ "suppression", "flanking", "combat_planning" }) do
		T.falsy(CT.alb_can_serve(name), name .. " has no implementation yet")
	end
	for _, name in ipairs({ "retreat", "regroup" }) do
		T.truthy(CT.alb_can_serve(name), name .. " is survival and must stay with ALB")
	end
end)

T.test("the legacy assists are marked deprecated", function()
	local ALB = load()
	local CT = ALB.provider_contract
	T.truthy(CT.is_deprecated("assist"))
	T.truthy(CT.is_deprecated("escort"))
	T.falsy(CT.is_deprecated("retreat"))
	T.falsy(CT.is_deprecated("engage"))
end)

T.test("the capability list is stable and sorted", function()
	local ALB = load()
	local list = ALB.provider_contract.CAPABILITY_LIST
	for i = 2, #list do
		T.truthy(list[i - 1] < list[i], "the capability list is not sorted")
	end
end)

T.test("servable names exactly the capabilities ALB implements", function()
	local ALB = load()
	local servable = ALB.provider_contract.servable()
	local set = {}
	for _, name in ipairs(servable) do set[name] = true end
	T.truthy(set.retreat); T.truthy(set.regroup)
	T.truthy(set.assist); T.truthy(set.escort)
	T.truthy(set.engage, "the Crew Combat Brain must advertise engage")
	T.truthy(set.target_selection, "the Crew Combat Brain must advertise target_selection")
	T.truthy(set.advanced_positioning, "the Crew Combat Brain must advertise advanced_positioning")
	T.falsy(set.suppression, "suppression has no implementation yet")
	T.falsy(set.flanking, "flanking has no implementation yet")
	T.falsy(set.combat_planning, "combat_planning has no implementation yet")
end)

--============================================================================
-- validation
--============================================================================

T.test("a well-formed definition validates", function()
	local ALB = load()
	T.truthy(ALB.provider_contract.validate(valid_def()))
end)

T.test("an unknown capability is refused, with the offending name in the reason", function()
	-- Silently accepting a typo produces a mod that looks installed and owns
	-- nothing, which is the hardest kind of bug to report.
	local ALB = load()
	local ok, why = ALB.provider_contract.validate(
		valid_def({ capabilities = { "engage", "teleportation" } }))
	T.falsy(ok)
	T.truthy(why:find("teleportation", 1, true), "the reason must name it: " .. tostring(why))
end)

T.test("every required field is required", function()
	local ALB = load()
	for _, field in ipairs({ "id", "name", "api_version", "capabilities" }) do
		local def = valid_def()
		def[field] = nil
		local ok, why = ALB.provider_contract.validate(def)
		T.falsy(ok, "a definition without " .. field .. " must not validate")
		T.truthy(why:find(field, 1, true), "the reason must name " .. field)
	end
end)

T.test("an unsupported api_version is refused", function()
	local ALB = load()
	T.falsy(ALB.provider_contract.validate(valid_def({ api_version = 99 })))
	T.falsy(ALB.provider_contract.validate(valid_def({ api_version = "1" })))
end)

T.test("an empty capability list is refused", function()
	local ALB = load()
	T.falsy(ALB.provider_contract.validate(valid_def({ capabilities = {} })))
	T.falsy(ALB.provider_contract.validate(valid_def({ capabilities = "engage" })))
end)

T.test("a duplicated capability is refused", function()
	local ALB = load()
	local ok, why = ALB.provider_contract.validate(
		valid_def({ capabilities = { "engage", "engage" } }))
	T.falsy(ok)
	T.truthy(why:find("twice", 1, true))
end)

T.test("optional callbacks must be functions when present", function()
	local ALB = load()
	for _, name in ipairs({ "wants_control", "on_suspend", "on_resume", "is_busy",
		"on_revoke", "on_retire" }) do
		local ok = ALB.provider_contract.validate(valid_def({ [name] = "not a function" }))
		T.falsy(ok, name .. " must be rejected when it is not a function")
	end
end)

T.test("junk is refused without raising", function()
	local ALB = load()
	T.falsy(ALB.provider_contract.validate(nil))
	T.falsy(ALB.provider_contract.validate("a string"))
	T.falsy(ALB.provider_contract.validate({}))
end)

T.test("resume kinds are published and closed", function()
	local ALB = load()
	local CT = ALB.provider_contract
	for _, kind in ipairs({ "idle", "loot_pickup", "loot_deliver", "loot_await_dest",
		"loot_staging", "interaction" }) do
		T.truthy(CT.is_resume_kind(kind), kind .. " should be a published resume kind")
	end
	T.falsy(CT.is_resume_kind("dancing"))
end)

--============================================================================
-- the lifecycle: reaching active
--============================================================================

T.test("a registered, valid, beating provider becomes ready", function()
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	local next_state, reason = ALB.provider_lifecycle.step(S.UNAVAILABLE, healthy())
	T.eq(next_state, S.READY)
	T.eq(reason, "registered")
end)

T.test("an unregistered provider stays unavailable", function()
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	T.eq(ALB.provider_lifecycle.step(S.UNAVAILABLE, healthy({ registered = false })), S.UNAVAILABLE)
end)

T.test("an invalid or silent definition cannot leave unavailable", function()
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	T.eq(ALB.provider_lifecycle.step(S.UNAVAILABLE, healthy({ contract_valid = false })), S.UNAVAILABLE)
	T.eq(ALB.provider_lifecycle.step(S.UNAVAILABLE, healthy({ heartbeat_fresh = false })), S.UNAVAILABLE)
end)

T.test("a selected ready provider becomes active", function()
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	local next_state, reason = ALB.provider_lifecycle.step(S.READY, healthy())
	T.eq(next_state, S.ACTIVE)
	T.eq(reason, "selected")
end)

T.test("an unselected ready provider waits", function()
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	T.eq(ALB.provider_lifecycle.step(S.READY, healthy({ selected = false })), S.READY)
end)

T.test("an active provider that loses the selection returns to ready", function()
	-- Ordinary, not a fault: a higher-priority provider registered, or everything
	-- this one served was claimed elsewhere.
	local ALB = load()
	local S = ALB.provider_lifecycle.STATE
	local next_state, reason = ALB.provider_lifecycle.step(S.ACTIVE, healthy({ selected = false }))
	T.eq(next_state, S.READY)
	T.eq(reason, "deselected")
end)

--============================================================================
-- the lifecycle: failing
--============================================================================

T.test("silence fails a provider from every live state", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	for _, state in ipairs({ S.READY, S.ACTIVE, S.SUSPENDED, S.RECOVERING }) do
		local next_state, reason = LC.step(state, healthy({ heartbeat_fresh = false }))
		T.eq(next_state, S.FAILED, "silence must fail a provider in " .. state)
		T.eq(reason, "heartbeat_timeout")
	end
end)

T.test("a contract violation fails a provider from every live state", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	for _, state in ipairs({ S.READY, S.ACTIVE, S.SUSPENDED, S.RECOVERING }) do
		local next_state, reason = LC.step(state, healthy({ violated = true }))
		T.eq(next_state, S.FAILED, "a breach must fail a provider in " .. state)
		T.eq(reason, "contract_violation")
	end
end)

T.test("accumulated callback strikes fail a provider", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.eq(LC.step(S.ACTIVE, healthy({ strikes = 2 })), S.ACTIVE, "below the limit, carry on")
	local next_state, reason = LC.step(S.ACTIVE, healthy({ strikes = 3 }))
	T.eq(next_state, S.FAILED)
	T.eq(reason, "callback_strikes")
end)

T.test("the strike limit is configurable", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.eq(LC.step(S.ACTIVE, healthy({ strikes = 1 }), { max_strikes = 1 }), S.FAILED)
	T.eq(LC.step(S.ACTIVE, healthy({ strikes = 5 }), { max_strikes = 10 }), S.ACTIVE)
end)

T.test("failure checks run before promotion", function()
	-- A provider that has just gone silent must not be handed ownership on the same
	-- step that notices it, however selectable it looks.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.eq(LC.step(S.READY, healthy({ heartbeat_fresh = false, selected = true })), S.FAILED)
end)

T.test("an unrecognised state fails closed", function()
	-- Failing rather than guessing means the provider owns nothing until it proves
	-- itself, and the built-in behaviour is always there to fall back on.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local next_state, reason = LC.step("something nobody defined", healthy())
	T.eq(next_state, LC.STATE.FAILED)
	T.eq(reason, "invalid_state")
end)

--============================================================================
-- the lifecycle: leaving, pausing, coming back
--============================================================================

T.test("unregistering makes a provider unavailable, not failed", function()
	-- The distinction matters: `failed` can be recovered from by beating,
	-- `unavailable` requires registering again.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	local next_state, reason = LC.step(S.ACTIVE, healthy({ registered = false }))
	T.eq(next_state, S.UNAVAILABLE)
	T.eq(reason, "unregistered")
end)

T.test("switching a provider off suspends it rather than failing it", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	local next_state, reason = LC.step(S.ACTIVE, healthy({ enabled = false }))
	T.eq(next_state, S.SUSPENDED)
	T.eq(reason, "disabled")
	T.eq(LC.step(S.SUSPENDED, healthy({ enabled = false })), S.SUSPENDED)
end)

T.test("re-enabling a suspended provider is immediate", function()
	-- A pause is not a fault, so nothing needs proving on the way back.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	local next_state, reason = LC.step(S.SUSPENDED, healthy())
	T.eq(next_state, S.READY)
	T.eq(reason, "re-enabled")
end)

T.test("a suspended provider is still expected to beat", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	T.eq(LC.step(LC.STATE.SUSPENDED, healthy({ enabled = false, heartbeat_fresh = false })),
		LC.STATE.FAILED)
end)

T.test("a failed provider that answers again enters probation", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	local next_state, reason = LC.step(S.FAILED, healthy())
	T.eq(next_state, S.RECOVERING)
	T.eq(reason, "responding again")
end)

T.test("a failed provider still in breach stays failed", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.eq(LC.step(S.FAILED, healthy({ heartbeat_fresh = false })), S.FAILED)
	T.eq(LC.step(S.FAILED, healthy({ violated = true })), S.FAILED)
	T.eq(LC.step(S.FAILED, healthy({ strikes = 1 })), S.FAILED,
		"any outstanding strike keeps it out")
end)

T.test("probation must be served in full before ownership returns", function()
	-- Without this, an intermittently-failing provider would take and lose combat
	-- every few seconds and bots would flip between two brains mid-fight.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.eq(LC.step(S.RECOVERING, healthy({ clean_beats = 0 })), S.RECOVERING)
	T.eq(LC.step(S.RECOVERING, healthy({ clean_beats = 2 })), S.RECOVERING)
	local next_state, reason = LC.step(S.RECOVERING, healthy({ clean_beats = 3 }))
	T.eq(next_state, S.READY)
	T.eq(reason, "probation served")
end)

T.test("recovering never jumps straight to active", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	T.eq(LC.step(LC.STATE.RECOVERING, healthy({ clean_beats = 99, selected = true })),
		LC.STATE.READY, "probation ends at ready, not at active")
end)

T.test("the probation length is configurable", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	T.eq(LC.step(LC.STATE.RECOVERING, healthy({ clean_beats = 1 }), { probation_beats = 1 }),
		LC.STATE.READY)
end)

T.test("retiring wins from every state and is terminal", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	for _, state in ipairs({ S.UNAVAILABLE, S.READY, S.ACTIVE, S.SUSPENDED,
		S.FAILED, S.RECOVERING }) do
		local next_state, reason = LC.step(state, healthy({ retiring = true }))
		T.eq(next_state, S.RETIRED, "retiring must win from " .. state)
		T.eq(reason, "retired")
	end
	T.eq(LC.step(S.RETIRED, healthy()), S.RETIRED, "retired is terminal")
	T.eq(LC.step(S.RETIRED, healthy({ retiring = false })), S.RETIRED)
end)

--============================================================================
-- ownership follows the state, not the priority
--============================================================================

T.test("only an active provider owns capabilities", function()
	-- The invariant the whole compatibility layer rests on. Anything else means the
	-- built-in provider has the capabilities back, within the same scan.
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	T.truthy(LC.owns_capabilities(S.ACTIVE))
	for _, state in ipairs({ S.UNAVAILABLE, S.READY, S.SUSPENDED, S.FAILED,
		S.RECOVERING, S.RETIRED }) do
		T.falsy(LC.owns_capabilities(state), state .. " must own nothing")
	end
end)

T.test("is_live distinguishes registered-and-healthy from gone", function()
	local ALB = load()
	local LC = ALB.provider_lifecycle
	local S = LC.STATE
	for _, state in ipairs({ S.READY, S.ACTIVE, S.SUSPENDED, S.RECOVERING }) do
		T.truthy(LC.is_live(state), state .. " should count as live")
	end
	for _, state in ipairs({ S.UNAVAILABLE, S.FAILED, S.RETIRED }) do
		T.falsy(LC.is_live(state), state .. " should not count as live")
	end
end)
