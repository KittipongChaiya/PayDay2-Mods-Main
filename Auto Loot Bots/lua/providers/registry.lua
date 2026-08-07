-- Auto Loot Bots :: combat provider registry (v5.7)
--
-- The public front door for an external combat AI, and the thing that decides who
-- owns what.
--
--   AutoLootBots.combat_ai:register_provider{ ... }
--   AutoLootBots.combat_ai:heartbeat("your_mod_id", { capabilities = { engage = "ok" } })
--   AutoLootBots.combat_ai:unregister("your_mod_id")
--
-- OWNERSHIP IS PER CAPABILITY, NOT PER PROVIDER. This is the single most important
-- thing about this file. A mod that declares `engage` has said "I decide how to
-- fight" -- it has not said "stop keeping your bots alive", and Auto Loot Bots
-- keeps retreating and regrouping exactly as before. Only a declaration of
-- `retreat` replaces retreating. Two different mods can own two different
-- capabilities at the same time and neither is diminished by the other.
--
-- The ownership map is built as a LOOKUP WITH A DEFAULT, never as a list of
-- overrides: every capability starts at the built-in provider (where the built-in
-- provider can serve it at all) and is reassigned only if some eligible external
-- provider claims it. A capability nobody claims therefore cannot fall through a
-- gap -- there is no gap to fall through.
--
-- ELIGIBILITY IS A LIFECYCLE STATE, NOT A PRIORITY. Priority only breaks ties
-- between providers that are already healthy. A provider that has gone silent,
-- thrown too often, breached the contract or been switched off is not ranked lower
-- -- it is not in the contest at all, and everything it held is back with the
-- built-in provider in the same scan.
--
-- REVOCATION IS NON-STRANDING. When a provider loses ownership involuntarily,
-- every suspension token it holds is released in the same pass. Its bots rejoin
-- the loot flow with their bags still linked, their reservations still held and
-- their interaction instances un-frozen with the clocks they had when the fight
-- started. That is the entire promise of this layer, and tests/test_provider_
-- failure.lua exists to keep it true.

local ALB = _G.AutoLootBots

ALB.combat_ai = ALB.combat_ai or (ALB.Manager and ALB.Manager.new("combat_ai"))
	or { name = "combat_ai", enabled = true }
local RG = ALB.combat_ai

RG._providers = RG._providers or {}    -- id -> { def, state, since, reason }
RG._order = RG._order or {}            -- registration order, for stable listing
RG._owner = RG._owner or {}            -- capability -> provider id
RG._now = RG._now or 0

--============================================================================
-- registration
--============================================================================

-- Register (or replace, idempotent by id) a combat provider.
--
-- Refusal is total and loud: a definition that fails validation is rejected with
-- the specific field named, rather than half-accepted. A partially-registered
-- provider would present in-game as a combat mod that appears installed and does
-- nothing, which is the hardest kind of bug for a player to report.
function RG:register_provider(def)
	local CT = ALB.provider_contract
	local ok, why = CT.validate(def)
	if not ok then
		ALB.logger:warn(ALB.logger.SUB.combat, nil,
			"combat provider rejected: %s", tostring(why))
		return nil
	end

	local existing = self._providers[def.id]
	local entry = {
		def = def,
		state = existing and existing.state or ALB.provider_lifecycle.STATE.UNAVAILABLE,
		since = self._now,
		registered_at = existing and existing.registered_at or self._now,
		reason = nil,
	}
	self._providers[def.id] = entry
	if not existing then
		self._order[#self._order + 1] = def.id
	end
	-- A re-registration is a fresh start: whatever the previous definition did
	-- wrong should not be held against the new one.
	if ALB.provider_health then
		ALB.provider_health:clear_strikes(def.id)
		ALB.provider_health:clear_violation(def.id)
	end

	ALB.logger:info(ALB.logger.SUB.combat, nil,
		"combat provider registered: %s (%s) -- capabilities: %s",
		tostring(def.name), tostring(def.id), table.concat(def.capabilities, ", "))
	self:_resolve()
	return def
end

-- Remove a provider. Everything it owned reverts immediately, and anything it was
-- holding is handed back.
function RG:unregister(id, reason)
	local entry = self._providers[id]
	if not entry then return false end
	-- Drive the state machine to RETIRED before dropping the entry, rather than
	-- deleting it behind the machine's back. That way the lifecycle really is the
	-- single description of a provider's life -- the departure is announced, and
	-- the RETIRED branch of _advance releases whatever it was holding.
	entry.retiring = true
	self:_advance(id, entry)
	ALB.provider_health:call(entry.def, "on_retire", tostring(reason or "unregistered"))
	self._providers[id] = nil
	for i = 1, #self._order do
		if self._order[i] == id then table.remove(self._order, i) break end
	end
	if ALB.provider_health then ALB.provider_health:forget(id) end
	local freed = self:_release_holds(id)
	ALB.logger:info(ALB.logger.SUB.combat, nil,
		"combat provider '%s' unregistered (%s)%s", tostring(id),
		tostring(reason or "no reason given"),
		freed > 0 and string.format(", released %d suspension(s)", freed) or "")
	self:_resolve()
	return true
end

-- Record a heartbeat. Unknown ids are ignored rather than recorded, so a stale
-- timer in an unloaded mod cannot keep a phantom provider looking alive.
function RG:heartbeat(id, info)
	if not self._providers[id] then return false end
	return ALB.provider_health:beat(id, self._now, info)
end

function RG:provider(id)
	local entry = self._providers[id]
	return entry and entry.def or nil
end

function RG:state_of(id)
	local entry = self._providers[id]
	return entry and entry.state or ALB.provider_lifecycle.STATE.UNAVAILABLE
end

function RG:count()
	local n = 0
	for _ in pairs(self._providers) do n = n + 1 end
	return n
end

--============================================================================
-- eligibility and ownership
--============================================================================

-- Is this provider allowed to own capabilities right now?
--
-- Both READY and ACTIVE count: ownership is computed BEFORE the lifecycle steps,
-- and a provider that owned nothing last scan has to be able to win something
-- this one or it could never become active at all.
function RG:_eligible(entry)
	local S = ALB.provider_lifecycle.STATE
	if entry.state ~= S.READY and entry.state ~= S.ACTIVE then return false end
	if not self:_enabled(entry) then return false end
	return true
end

-- Is this provider switched on? Two gates: the player's master setting, which
-- turns off delegation to every external provider at once, and the provider's own
-- optional predicate.
function RG:_enabled(entry)
	local CT = ALB.provider_contract
	if entry.def.id ~= CT.BUILTIN_ID then
		if not (ALB.settings and ALB.settings.external_combat_ai) then return false end
	end
	local ok, res = ALB.provider_health:call(entry.def, "enabled")
	if not ok then return false end
	if res == nil then return true end
	return res and true or false
end

local function priority_of(def)
	local CT = ALB.provider_contract
	if def.id == CT.BUILTIN_ID then return CT.BUILTIN_PRIORITY end
	return def.priority or CT.DEFAULT_PRIORITY
end

-- Work out who owns each capability.
--
-- Deterministic: candidates are compared by priority and then by id, so the same
-- set of providers always produces the same map. A map that reshuffled between
-- scans would have bots changing brains for no reason.
function RG:_compute_ownership()
	local CT = ALB.provider_contract
	local HL = ALB.provider_health
	local owner = {}

	-- Start from the default: anything Auto Loot Bots can serve is ours.
	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		if CT.alb_can_serve(cap) then owner[cap] = CT.BUILTIN_ID end
	end

	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		local best, best_priority
		for _, id in ipairs(self._order) do
			local entry = self._providers[id]
			if entry and id ~= CT.BUILTIN_ID and self:_eligible(entry) then
				local declares = false
				for i = 1, #entry.def.capabilities do
					if entry.def.capabilities[i] == cap then declares = true break end
				end
				-- A capability the provider itself reports as unhealthy is not
				-- claimed: it keeps everything else and this one comes back to us.
				if declares and HL:capability_ok(id, cap) then
					local p = priority_of(entry.def)
					if not best or p > best_priority or (p == best_priority and id < best) then
						best, best_priority = id, p
					end
				end
			end
		end
		if best then owner[cap] = best end
	end
	return owner
end

-- Recompute ownership and announce any change. Called whenever the provider set
-- or any provider's state moves, so a change is visible in the same scan it
-- happens rather than at the next tick.
function RG:_resolve()
	local before = self._owner
	local after = self:_compute_ownership()
	self._owner = after

	local changed = {}
	local CT = ALB.provider_contract
	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		if before[cap] ~= after[cap] then
			changed[#changed + 1] = {
				capability = cap,
				from = before[cap] and tostring(before[cap]) or nil,
				to = after[cap] and tostring(after[cap]) or nil,
			}
		end
	end
	if #changed == 0 then return changed end

	for i = 1, #changed do
		local c = changed[i]
		ALB.logger:info(ALB.logger.SUB.combat, nil, "capability '%s': %s -> %s",
			c.capability, tostring(c.from or "unserved"), tostring(c.to or "unserved"))
	end
	if ALB.events and ALB.events.emit then
		ALB.events:emit(CT.EVENT.OWNERSHIP_CHANGED, { changes = changed, t = self._now })
	end
	if ALB.blackboard then ALB.blackboard:set("capability_owners", self:ownership()) end
	return changed
end

--== the consumer interface ==================================================

-- Who owns this capability? nil when nobody does -- which is the honest answer
-- for a combat capability with no provider installed, because Auto Loot Bots does
-- not do it.
function RG:owner_of(capability)
	return self._owner[capability]
end

-- Does Auto Loot Bots serve this capability itself right now?
--
-- The question every survival behaviour asks before it acts. False means somebody
-- else owns it and our version must stay out of the way.
function RG:serves(capability)
	return self._owner[capability] == ALB.provider_contract.BUILTIN_ID
end

-- Is an external provider currently owning anything at all?
function RG:external_active()
	local CT = ALB.provider_contract
	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		local owner = self._owner[cap]
		if owner and owner ~= CT.BUILTIN_ID then return true, owner end
	end
	return false
end

-- Every provider owning at least one capability, as definitions.
function RG:active_providers()
	local CT = ALB.provider_contract
	local seen, out = {}, {}
	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		local id = self._owner[cap]
		if id and id ~= CT.BUILTIN_ID and not seen[id] then
			seen[id] = true
			local entry = self._providers[id]
			if entry then out[#out + 1] = entry.def end
		end
	end
	return out
end

-- A plain capability -> owner-id map, safe to hand out.
function RG:ownership()
	local out = {}
	for cap, id in pairs(self._owner) do out[cap] = tostring(id) end
	return out
end

--============================================================================
-- the tick: health, lifecycle, ownership
--============================================================================

function RG:_observe(entry, id)
	local HL = ALB.provider_health
	local CT = ALB.provider_contract
	local timeout = (ALB.settings and ALB.settings.combat_heartbeat_timeout)
		or (ALB.C and ALB.C.provider_heartbeat_timeout) or 6.0
	return {
		registered = true,
		contract_valid = CT.validate(entry.def) and true or false,
		heartbeat_fresh = HL:fresh(id, self._now, timeout, entry.registered_at),
		enabled = self:_enabled(entry),
		selected = self:_owns_anything(id),
		violated = HL:violation(id) ~= nil,
		strikes = HL:strikes(id),
		clean_beats = HL:clean_beats(id),
		retiring = entry.retiring and true or false,
	}
end

function RG:_owns_anything(id)
	for _, owner in pairs(self._owner) do
		if owner == id then return true end
	end
	return false
end

-- Release everything a provider is holding, so nothing is stranded when it loses
-- ownership. Returns how many suspensions were freed.
function RG:_release_holds(id)
	if not (ALB.suspension and ALB.suspension.release_by_provider) then return 0 end
	local ok, n = pcall(function()
		return ALB.suspension:release_by_provider(id, self._now)
	end)
	return (ok and n) or 0
end

-- Move one provider through its lifecycle and react to the transition.
function RG:_advance(id, entry)
	local LC = ALB.provider_lifecycle
	local HL = ALB.provider_health
	local S = LC.STATE
	local cfg = {
		probation_beats = (ALB.C and ALB.C.provider_probation_beats) or nil,
		max_strikes = (ALB.C and ALB.C.provider_strikes) or nil,
	}
	local next_state, reason = LC.step(entry.state, self:_observe(entry, id), cfg)
	if next_state == entry.state then return false end

	local was = entry.state
	entry.state = next_state
	entry.since = self._now
	entry.reason = reason

	-- Entering FAILED is the case everything else is built around: ownership must
	-- be gone and every hold released before another scan runs.
	if next_state == S.FAILED then
		HL:note_failure(id)
		local freed = self:_release_holds(id)
		HL:call(entry.def, "on_revoke", tostring(reason))
		ALB.logger:warn(ALB.logger.SUB.combat, nil,
			"combat provider '%s' failed (%s); built-in behaviour restored%s",
			tostring(id), tostring(reason),
			freed > 0 and string.format(", %d suspension(s) released", freed) or "")
		if ALB.events and ALB.events.emit then
			ALB.events:emit(ALB.provider_contract.EVENT.PROVIDER_REVOKED,
				{ provider = tostring(id), reason = tostring(reason), t = self._now })
		end
	elseif next_state == S.SUSPENDED or next_state == S.UNAVAILABLE
		or next_state == S.RETIRED then
		-- Voluntary or administrative departures still must not leave holds behind.
		self:_release_holds(id)
		ALB.logger:info(ALB.logger.SUB.combat, nil,
			"combat provider '%s': %s -> %s (%s)", tostring(id), was, next_state,
			tostring(reason or "-"))
	else
		ALB.logger:info(ALB.logger.SUB.combat, nil,
			"combat provider '%s': %s -> %s (%s)", tostring(id), was, next_state,
			tostring(reason or "-"))
	end

	if ALB.events and ALB.events.emit then
		ALB.events:emit(ALB.provider_contract.EVENT.PROVIDER_CHANGED, {
			provider = tostring(id), from = was, to = next_state,
			reason = reason and tostring(reason) or nil, t = self._now,
		})
	end
	return true
end

function RG:tick(t)
	self._now = t or 0

	-- Ownership first, so `selected` reflects this scan; then the lifecycle; then
	-- ownership again, because a provider that just failed must not still be
	-- holding capabilities when anything downstream reads the map.
	--
	-- Resolved even with no providers registered -- the stock install -- because
	-- the map is what tells the survival behaviours they are still in charge. An
	-- early return here left it empty, which reads as "somebody else owns retreat"
	-- and would silently stop bots getting out of the open.
	self:_resolve()
	if next(self._providers) == nil then return end

	local moved = false
	for _, id in ipairs(self._order) do
		local entry = self._providers[id]
		if entry then
			local ok, changed = pcall(function() return self:_advance(id, entry) end)
			if ok and changed then moved = true end
		end
	end
	if moved then self:_resolve() end
end

--============================================================================
-- lifecycle boundaries
--============================================================================

-- Retire every external provider and hand everything back. Called when the heist
-- ends: a provider registered for one session must not silently own combat in the
-- next one, and the registration itself does not survive a teardown.
function RG:_retire_all(reason)
	local CT = ALB.provider_contract
	local ids = {}
	for _, id in ipairs(self._order) do
		if id ~= CT.BUILTIN_ID then ids[#ids + 1] = id end
	end
	for i = 1, #ids do
		self:unregister(ids[i], reason or "heist ended")
	end
end

function RG:on_start()
	self._now = 0
	self:_resolve()
end

function RG:on_stop()
	self:_retire_all("heist ended")
	if ALB.provider_health then ALB.provider_health:reset() end
	self:_resolve()
end

--== diagnostics =============================================================

-- One row per provider, as plain values.
function RG:status(now)
	local out = {}
	for _, id in ipairs(self._order) do
		local entry = self._providers[id]
		if entry then
			local owned = {}
			for _, cap in ipairs(ALB.provider_contract.CAPABILITY_LIST) do
				if self._owner[cap] == id then owned[#owned + 1] = cap end
			end
			out[#out + 1] = {
				id = tostring(id),
				name = tostring(entry.def.name),
				state = entry.state,
				reason = entry.reason,
				priority = priority_of(entry.def),
				owns = table.concat(owned, ","),
				age = (now or self._now) - (entry.since or 0),
			}
		end
	end
	return out
end

function RG:describe()
	local CT = ALB.provider_contract
	local external, id = self:external_active()
	if not external then return "built-in survival only (no external combat AI)" end
	local owned = {}
	for _, cap in ipairs(CT.CAPABILITY_LIST) do
		if self._owner[cap] and self._owner[cap] ~= CT.BUILTIN_ID then
			owned[#owned + 1] = cap
		end
	end
	return string.format("%s owns %s", tostring(id), table.concat(owned, ", "))
end

-- Seed the ownership map at load rather than leaving it empty until the first
-- tick. A consumer that asks before then -- the self-test does, and so does any
-- survival behaviour evaluated on the first scan -- must be told the truth: with
-- nothing registered, survival is ours. Seeded directly rather than through
-- _resolve so this is not announced as a change; it is the initial state.
if next(RG._owner) == nil then
	RG._owner = RG:_compute_ownership()
end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(RG)
end

return RG
