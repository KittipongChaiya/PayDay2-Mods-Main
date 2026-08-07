-- Auto Loot Bots :: adaptive teamwork (v5)
--
-- Turns the mission plan into a division of labour: which bot is covering which
-- concern, who is carrying too much, and whether any resource is being held by a
-- bot that no longer exists.
--
-- WHAT THIS LAYER ACTUALLY DOES, honestly scoped:
--
--   * ROLES are PUBLISHED, not enforced. Each bot is given a role derived from
--     the plan (support / anchor / looter / scout) and that map goes on the
--     blackboard. Nothing consumes it yet -- the humanisation and combat layers
--     do, in V5.5 and V5.7 -- but publishing it changes no behaviour, so unlike
--     an unread bot ALLOCATION (see the arbiter's note about "defend") there is
--     nothing here to regress.
--
--   * OVERLOAD is PUBLISHED. A bot holding more claims than the threshold is
--     named on the blackboard and warned about once. That is a diagnostic today
--     and an input to redistribution later.
--
--   * ORPHANED CLAIMS ARE REAPED. This is the only thing here that acts, and it
--     is purely corrective: a resource claimed by a bot that is no longer on the
--     roster is released so somebody else can take it. `release_all_by` has
--     existed on the blackboard since v4 and nothing has ever called it; task
--     types with an `is_valid` predicate clean up after themselves, but a claim
--     made outside that lifecycle had no owner-level safety net at all.
--
-- REFUSING TO ACT IS THE IMPORTANT PART. An unreadable roster makes every claim
-- look orphaned, and releasing the crew's entire workload on the strength of that
-- would be far worse than leaking one claim. So: nothing is reaped outside a
-- heist, nothing is reaped when the roster is empty or unreadable, and an orphan
-- must be seen on several consecutive scans before anything is released -- a bot
-- missing from one roster read is not a dead bot.
--
-- ORDERING AND THE CRASH THIS MODULE ONCE SHIPPED. Role assignment must be
-- stable, or bots swap roles whenever the engine happens to list them in a
-- different order. Stability needs an ordering, and the obvious one --
-- `table.sort` over `unit:key()` -- is fatal: unit keys are USERDATA in-engine
-- with no `<` operator, so the sort raises, the registry's pcall swallows it, and
-- the manager silently does nothing every scan while filling the log. That
-- shipped once. The rule, applied throughout: sort a `tostring()` projection,
-- keep the RAW key as the identity consumers look up by.

local ALB = _G.AutoLootBots

ALB.teamwork = ALB.teamwork or (ALB.Manager and ALB.Manager.new("teamwork"))
	or { name = "teamwork", enabled = true }
local TW = ALB.teamwork

TW._roles = TW._roles or {}          -- raw bot key -> role
TW._overloaded = TW._overloaded or {}
TW._orphan_seen = TW._orphan_seen or {}  -- resource -> consecutive sightings

TW.ROLE = {
	LOOTER = "looter",    -- moving loot: the default, and most of the crew
	ANCHOR = "anchor",    -- holding a place: an objective, or ground under fire
	SUPPORT = "support",  -- helping the crew: reviving, covering
	SCOUT = "scout",      -- ahead of the crew: the escape, the next room
}

-- Which concern each planned step calls for. A step with no entry contributes no
-- role, so the planner can grow new steps without this table having to grow with
-- it -- an unmapped step simply does not change the division of labour.
-- v5.7: `defend` is gone from the mapping because it is gone from the plan --
-- combat planning left the mod with it. ANCHOR survives for holding an objective,
-- which is a logistics concern.
TW.STEP_ROLE = {
	revive = TW.ROLE.SUPPORT,
	fix_drill = TW.ROLE.ANCHOR,
	collect_loot = TW.ROLE.LOOTER,
	deliver_loot = TW.ROLE.LOOTER,
	stage_loot = TW.ROLE.LOOTER,
	go_escape = TW.ROLE.SCOUT,
}

--============================================================================
-- pure core (headless-testable; no engine access below this banner)
--============================================================================

-- The roles this plan calls for, in plan order and deduplicated. Plan order IS
-- priority order (the mission domain lists urgent concerns first), which is what
-- makes truncating the list later a sensible thing to do.
function TW.needed_roles(steps)
	local out, seen = {}, {}
	for _, step in ipairs(steps or {}) do
		local role = TW.STEP_ROLE[step.task]
		if role and not seen[role] then
			seen[role] = true
			out[#out + 1] = role
		end
	end
	return out
end

-- Roles for `count` bots: cover each needed role once, then default the rest.
-- Index-based and deliberately free of keys, so the pure layer never has to know
-- what an engine key is. The caller zips the result against its own sorted crew.
--
-- With fewer bots than roles the tail is dropped, which -- because `needed` is in
-- plan order -- means the least urgent concern goes uncovered.
function TW.assign_roles(count, needed, default)
	local out = {}
	for i = 1, count do out[i] = needed[i] or default end
	return out
end

-- Owners holding more than `threshold` claims. Unordered: the caller does not
-- need an order, and imposing one would mean sorting owner keys.
function TW.detect_overload(counts, threshold)
	local out = {}
	for owner, n in pairs(counts or {}) do
		if n > (threshold or 3) then out[#out + 1] = owner end
	end
	return out
end

--============================================================================
-- manager
--============================================================================

-- The crew, ordered stably. Each entry keeps the RAW key (what consumers look up
-- by) alongside a string projection (what we are allowed to sort). See the header.
function TW:_sorted_crew(snap)
	local list = {}
	for _, unit in ipairs((snap.team and snap.team.bots) or {}) do
		local ok, key = pcall(function() return unit:key() end)
		if ok and key ~= nil then
			list[#list + 1] = { key = key, sort = tostring(key), unit = unit }
		end
	end
	table.sort(list, function(a, b) return a.sort < b.sort end)
	return list
end

-- Every owner key that currently belongs to a live crew member. Returns nil --
-- distinct from an empty set -- when the roster could not be read at all, so the
-- caller can tell "nobody is here" from "I do not know who is here".
function TW:_live_owners(snap)
	local allies = snap.team and snap.team.allies
	if type(allies) ~= "table" or #allies == 0 then return nil end
	local set, n = {}, 0
	for _, unit in ipairs(allies) do
		local ok, key = pcall(function() return unit:key() end)
		if ok and key ~= nil then
			set[key] = true
			n = n + 1
		end
	end
	if n == 0 then return nil end
	return set
end

-- Release resources held by owners who are no longer on the roster.
--
-- An orphan must be confirmed across `team_orphan_confirm` consecutive scans
-- before it is released: a bot absent from a single roster read (a state
-- transition, a spawn hiccup) is not a dead bot, and dropping its work would be a
-- real fault introduced while fixing a theoretical one.
function TW:_reap_orphans(snap)
	local BB = ALB.blackboard
	if not BB then return 0 end
	local live = self:_live_owners(snap)
	if not live then
		-- Roster unreadable: forget what we thought we knew rather than letting a
		-- half-built picture accumulate confirmations.
		self._orphan_seen = {}
		return 0
	end

	local confirm = (ALB.C and ALB.C.team_orphan_confirm) or 2
	local orphans = BB:orphan_claims(live)
	local seen, reaped = {}, 0
	for _, o in ipairs(orphans) do
		local n = (self._orphan_seen[o.resource] or 0) + 1
		if n >= confirm then
			BB:release(o.resource)
			reaped = reaped + 1
			ALB.logger:warn(ALB.logger.SUB.behavior, nil,
				"released orphaned claim on %s (owner %s is no longer on the crew)",
				tostring(o.resource), tostring(o.owner))
		else
			seen[o.resource] = n
		end
	end
	-- Anything not seen this scan drops out of the table, which is what resets the
	-- counter for a bot that came back.
	self._orphan_seen = seen
	return reaped
end

function TW:_clear()
	self._roles = {}
	self._overloaded = {}
	self._orphan_seen = {}
	if ALB.blackboard then
		ALB.blackboard:clear("team_roles")
		ALB.blackboard:clear("team_overloaded")
	end
end

function TW:tick(t)
	if not (ALB.settings and ALB.settings.team_coordination) then
		if next(self._roles) or next(self._orphan_seen) then self:_clear() end
		return
	end
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if not (snap and snap.in_heist) then
		if next(self._roles) then self:_clear() end
		return
	end

	self:_reap_orphans(snap)

	local crew = self:_sorted_crew(snap)

	-- The plan drives the division of labour; without one, everybody loots.
	local ok, steps = pcall(function()
		return ALB.mission_plan and ALB.mission_plan:steps()
	end)
	local needed = TW.needed_roles((ok and type(steps) == "table") and steps or {})
	local assigned = TW.assign_roles(#crew, needed, TW.ROLE.LOOTER)

	local roles = {}
	for i, entry in ipairs(crew) do roles[entry.key] = assigned[i] end
	self._roles = roles

	-- Overload is measured over the same crew, so a claim held by somebody who is
	-- not a bot cannot make a bot look overloaded.
	local BB = ALB.blackboard
	local counts = {}
	if BB then
		for _, entry in ipairs(crew) do counts[entry.key] = BB:count_by(entry.key) end
	end
	self._overloaded = TW.detect_overload(counts,
		(ALB.C and ALB.C.team_overload_claims) or 3)

	if BB then
		BB:set("team_roles", roles)
		BB:set("team_overloaded", self._overloaded)
	end
end

--== queries =================================================================

-- The role assigned to a bot, looked up by the key the engine hands back from
-- `unit:key()`. nil for a bot this layer has not seen.
function TW:role_of(bot_key) return self._roles[bot_key] end

function TW:overloaded() return self._overloaded end

-- Everyone currently holding `role`, as a list of raw keys.
function TW:with_role(role)
	local out = {}
	for key, r in pairs(self._roles) do
		if r == role then out[#out + 1] = key end
	end
	return out
end

-- One readable line for the diagnostics dump: how many bots hold each role.
function TW:describe()
	local counts, order = {}, { TW.ROLE.SUPPORT, TW.ROLE.ANCHOR, TW.ROLE.LOOTER, TW.ROLE.SCOUT }
	for _, r in pairs(self._roles) do counts[r] = (counts[r] or 0) + 1 end
	local parts = {}
	for _, role in ipairs(order) do
		if counts[role] then parts[#parts + 1] = role .. "=" .. counts[role] end
	end
	if #self._overloaded > 0 then
		parts[#parts + 1] = "overloaded=" .. #self._overloaded
	end
	return #parts > 0 and table.concat(parts, " ") or "no roles assigned"
end

function TW:on_start() self:_clear() end
function TW:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(TW)
end

return TW
