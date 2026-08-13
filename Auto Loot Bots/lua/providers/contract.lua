-- Auto Loot Bots :: the combat provider contract (v5.7)
--
-- The vocabulary and the rules of the compatibility layer, in one place, so that
-- what an external combat AI may claim is a matter of record rather than of
-- whatever the registry happened to accept.
--
-- THE CAPABILITY LIST IS CLOSED, AND THAT IS THE POINT. A provider declaring a
-- capability not named here is REFUSED -- not warned about, not partially
-- accepted. Two reasons:
--
--   * A typo would otherwise register silently and then own nothing, which
--     presents in-game as a combat mod that appears installed and does nothing.
--   * An open vocabulary is how a compatibility layer turns into a plugin
--     framework. Auto Loot Bots is a loot-logistics mod that delegates combat; it
--     is not a general extension host, and a closed list is what keeps that true
--     when the next good idea arrives.
--
-- WHAT AUTO LOOT BOTS MAY SERVE. v5.8 adds the Crew Combat Brain, a first-party
-- implementation of the core three: `engage`, `target_selection` and
-- `advanced_positioning` now default to the built-in provider like survival
-- already did. `suppression`, `flanking` and `combat_planning` remain unserved
-- until they exist -- Phase 3 work, not this one. A capability nobody owns falls
-- to the built-in provider ONLY if the built-in provider can serve it; otherwise
-- it is simply unserved, which is the honest outcome.
--
-- GRANULARITY IS THE WHOLE DESIGN. Ownership is per capability, never wholesale.
-- A provider that claims `engage` has said "I decide how to fight" and nothing
-- more -- it has not said "stop keeping your bots alive". Only a claim on
-- `retreat` replaces retreating, and only a claim on `regroup` replaces
-- regrouping.
--
-- Pure data and pure validation: no engine access, no state.

local ALB = _G.AutoLootBots

ALB.provider_contract = ALB.provider_contract or {}
local CT = ALB.provider_contract

-- The contract version a provider negotiates against. Bumped only when a shape
-- below changes incompatibly; new optional fields do not move it.
CT.VERSION = 1

-- Versions this build still understands. A provider built against an older
-- contract keeps working until its version is dropped from this list.
CT.SUPPORTED_VERSIONS = { [1] = true }

--============================================================================
-- capabilities
--============================================================================

-- `alb_can_serve` states whether Auto Loot Bots has any implementation of its own.
-- `deprecated` marks the two behaviours kept only for backward compatibility.
CT.CAPABILITIES = {
	-- Combat decision making. v5.8: the Crew Combat Brain gives Auto Loot Bots a
	-- first-party implementation of the core three; an external provider that
	-- claims one still wins it outright (BUILTIN_PRIORITY never competes).
	engage               = { alb_can_serve = true,
		about = "deciding to fight, and how" },
	target_selection     = { alb_can_serve = true,
		about = "choosing and prioritising targets" },
	suppression          = { alb_can_serve = false,
		about = "suppressing fire on a position" },
	flanking             = { alb_can_serve = false,
		about = "manoeuvring around an enemy" },
	advanced_positioning = { alb_can_serve = true,
		about = "tactical cover, firing angles, sightlines" },
	combat_planning      = { alb_can_serve = false,
		about = "multi-step combat plans and squad tactics" },

	-- Survival. Auto Loot Bots serves these unless somebody claims them.
	retreat = { alb_can_serve = true,
		about = "moving a bot out of a dangerous position" },
	regroup = { alb_can_serve = true,
		about = "bringing an isolated bot back to the crew" },

	-- Deprecated. Kept working for players who switched them on; see
	-- docs/MIGRATION-v5.7.md for the removal conditions.
	assist  = { alb_can_serve = true, deprecated = true,
		about = "moving toward an ally under fire (legacy)" },
	escort  = { alb_can_serve = true, deprecated = true,
		about = "staying near a player (legacy)" },
}

-- Stable, sorted list -- for menus, logs and tests that need a deterministic order.
CT.CAPABILITY_LIST = {}
for name in pairs(CT.CAPABILITIES) do
	CT.CAPABILITY_LIST[#CT.CAPABILITY_LIST + 1] = name
end
table.sort(CT.CAPABILITY_LIST)

function CT.is_capability(name)
	return type(name) == "string" and CT.CAPABILITIES[name] ~= nil
end

-- Can Auto Loot Bots serve this itself if nobody claims it?
function CT.alb_can_serve(name)
	local cap = CT.CAPABILITIES[name]
	return (cap and cap.alb_can_serve) and true or false
end

function CT.is_deprecated(name)
	local cap = CT.CAPABILITIES[name]
	return (cap and cap.deprecated) and true or false
end

-- Every capability the built-in provider can cover. Sorted, so the ownership map
-- is built in the same order every time.
function CT.servable()
	local out = {}
	for _, name in ipairs(CT.CAPABILITY_LIST) do
		if CT.alb_can_serve(name) then out[#out + 1] = name end
	end
	return out
end

--============================================================================
-- the built-in provider's identity
--============================================================================
-- Named here rather than in the registry because both the registry and the health
-- monitor have to recognise it, and because the rule it encodes -- the built-in
-- provider always loses a contest with an external one -- is part of the contract,
-- not an implementation detail.

CT.BUILTIN_ID = "alb_builtin"
CT.BUILTIN_PRIORITY = 0
CT.DEFAULT_PRIORITY = 100

--============================================================================
-- events
--============================================================================

CT.EVENT = {
	-- The set of registered providers, or which one is active, has changed.
	PROVIDER_CHANGED = "alb_combat_provider_changed",
	-- One or more capabilities changed hands.
	OWNERSHIP_CHANGED = "alb_capability_ownership_changed",
	-- A provider lost its capabilities involuntarily (silence, crash, breach).
	PROVIDER_REVOKED = "alb_combat_provider_revoked",
}

--============================================================================
-- validation
--============================================================================

-- Check a provider definition. Returns true, or false plus a reason naming the
-- exact field -- the reason is logged verbatim, because "your definition is
-- invalid" is not something an author can act on.
--
-- Refusal is total: nothing is half-registered. A definition that partially took
-- would fail later, somewhere else, as a provider that seems installed and does
-- nothing.
function CT.validate(def)
	if type(def) ~= "table" then return false, "definition must be a table" end
	if type(def.id) ~= "string" or def.id == "" then
		return false, "id must be a non-empty string"
	end
	if type(def.name) ~= "string" or def.name == "" then
		return false, "name must be a non-empty string"
	end
	if type(def.api_version) ~= "number" then
		return false, "api_version must be a number"
	end
	if not CT.SUPPORTED_VERSIONS[def.api_version] then
		return false, string.format("api_version %s is not supported (this build speaks %d)",
			tostring(def.api_version), CT.VERSION)
	end
	if type(def.capabilities) ~= "table" or #def.capabilities == 0 then
		return false, "capabilities must be a non-empty list"
	end
	local seen = {}
	for i = 1, #def.capabilities do
		local cap = def.capabilities[i]
		if not CT.is_capability(cap) then
			return false, string.format("unknown capability '%s' (see providers/contract.lua)",
				tostring(cap))
		end
		if seen[cap] then
			return false, string.format("capability '%s' declared twice", cap)
		end
		seen[cap] = true
	end
	if def.priority ~= nil and type(def.priority) ~= "number" then
		return false, "priority must be a number"
	end
	if def.heartbeat_interval ~= nil and
		(type(def.heartbeat_interval) ~= "number" or def.heartbeat_interval <= 0) then
		return false, "heartbeat_interval must be a positive number"
	end
	for _, name in ipairs({ "enabled", "wants_control", "on_suspend", "on_resume",
		"is_busy", "on_revoke", "on_retire" }) do
		if def[name] ~= nil and type(def[name]) ~= "function" then
			return false, name .. " must be a function if given"
		end
	end
	return true
end

--============================================================================
-- resume-point kinds
--============================================================================
-- Published so a provider can branch on what it interrupted -- and so the set is
-- documented somewhere a test can read.

CT.RESUME_KINDS = {
	idle = "the bot had no Auto Loot Bots work in progress",
	loot_pickup = "walking to a bag it had reserved",
	loot_deliver = "carrying a bag to a drop-off",
	loot_await_dest = "carrying a bag with nowhere to secure it yet",
	loot_staging = "carrying a bag to a forward staging point",
	interaction = "working a mission object, such as a drill",
}

function CT.is_resume_kind(kind)
	return type(kind) == "string" and CT.RESUME_KINDS[kind] ~= nil
end

return CT
