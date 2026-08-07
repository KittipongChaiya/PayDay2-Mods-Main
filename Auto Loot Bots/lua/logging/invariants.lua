-- Auto Loot Bots :: shared state invariants
--
-- The rules about what a consistent internal state looks like: no two bots on one
-- bag, the reservation table agreeing with itself, the blackboard's two indexes
-- matching, every job in a phase the state machine defines.
--
-- These live here, in one place, because two consumers need them and a second
-- copy would drift out of step with the first:
--
--   selftest.lua       runs them on demand and prints PASS/FAIL per check
--   logging/watchdog.lua  runs them continuously and warns when one breaks
--
-- Every check returns a list of human-readable problem descriptions -- empty when
-- the invariant holds. Returning strings rather than booleans is deliberate: a
-- warning that says *which* bag is double-claimed is actionable, and one that says
-- "reservation check failed" is not.
--
-- Pure reads. Nothing here ever repairs state: a checker that silently fixed
-- things would hide the bug it exists to surface.

local ALB = _G.AutoLootBots

ALB.log_invariants = ALB.log_invariants or {}
local INV = ALB.log_invariants

-- The phases jobs.lua's state machine can legitimately be in. Anything else means
-- something wrote a phase that no transition produces.
INV.VALID_JOB_PHASES = {
	pickup = true,
	deliver = true,
	await_dest = true,
	carry_interrupted = true,
	suspended = true,
	staging = true,
}

--============================================================================
-- reservations
--============================================================================
-- The reservation index is two tables that must mirror each other: `reserved`
-- maps bag -> bot, `bot_bag` maps bot -> bag. A disagreement means a bag can be
-- claimed twice, which is the single worst failure mode for this mod -- two bots
-- walking to the same bag while a third sits idle.
function INV.check_reservations()
	local problems = {}
	local A = ALB.assignment
	if not A then return problems end

	for bag_key, bot_key in pairs(A.reserved or {}) do
		if A.bot_bag and A.bot_bag[bot_key] ~= bag_key then
			problems[#problems + 1] = string.format(
				"reservation mismatch: bag %s is reserved to bot %s, but that bot holds %s",
				tostring(bag_key), tostring(bot_key), tostring(A.bot_bag[bot_key]))
		end
	end

	-- The reverse direction catches the case the forward scan cannot: two bots
	-- whose bot_bag entries name the same bag, where `reserved` only records one.
	local claimed_by = {}
	for bot_key, bag_key in pairs(A.bot_bag or {}) do
		if claimed_by[bag_key] then
			problems[#problems + 1] = string.format(
				"duplicate reservation: bag %s is held by both bot %s and bot %s",
				tostring(bag_key), tostring(claimed_by[bag_key]), tostring(bot_key))
		else
			claimed_by[bag_key] = bot_key
		end
	end

	return problems
end

--============================================================================
-- jobs
--============================================================================
-- No two active jobs may target the same bag, and every job must be in a phase
-- the state machine actually defines.
function INV.check_jobs()
	local problems = {}
	local J = ALB.jobs
	if not J or not J.by_bot then return problems end

	local seen = {}
	for bot_key, job in pairs(J.by_bot) do
		if job.bag_key then
			if seen[job.bag_key] then
				problems[#problems + 1] = string.format(
					"duplicate job: bag %s is targeted by both bot %s and bot %s",
					tostring(job.bag_key), tostring(seen[job.bag_key]), tostring(bot_key))
			else
				seen[job.bag_key] = bot_key
			end
		end
		if job.phase and not INV.VALID_JOB_PHASES[job.phase] then
			problems[#problems + 1] = string.format(
				"invalid state: bot %s is in unknown job phase '%s'",
				tostring(bot_key), tostring(job.phase))
		end
	end

	return problems
end

--============================================================================
-- blackboard
--============================================================================
-- The claim store is also two mirrored indexes: `_owner` maps resource -> owner,
-- `_owned` maps owner -> set of resources. A disagreement leaks a claim, which
-- makes a drill or an ECM point permanently unassignable for the rest of the heist.
function INV.check_blackboard()
	local problems = {}
	local BB = ALB.blackboard
	if not BB or not BB._owner or not BB._owned then return problems end

	for res, owner in pairs(BB._owner) do
		local set = BB._owned[owner]
		if not (set and set[res]) then
			problems[#problems + 1] = string.format(
				"claim leak: resource %s is owned by %s, but that owner's set does not list it",
				tostring(res), tostring(owner))
		end
	end

	for owner, set in pairs(BB._owned) do
		for res in pairs(set) do
			if BB._owner[res] ~= owner then
				problems[#problems + 1] = string.format(
					"claim leak: %s claims resource %s, but the owner index says %s",
					tostring(owner), tostring(res), tostring(BB._owner[res]))
			end
		end
	end

	return problems
end

--============================================================================
-- settings
--============================================================================
-- A live setting that is not part of the declared surface came from somewhere
-- unexpected -- a stale save file or another mod writing into our table.
function INV.check_settings()
	local problems = {}
	if not (ALB.settings and ALB.DEFAULTS) then return problems end
	for key in pairs(ALB.settings) do
		if ALB.DEFAULTS[key] == nil then
			problems[#problems + 1] = "unknown setting present: " .. tostring(key)
		end
	end
	return problems
end

--============================================================================
-- everything
--============================================================================
-- Run every check, returning `name -> problems`. Used by both consumers so a new
-- invariant added here is picked up by the self-test and the watchdog at once.
INV.ALL = {
	{ name = "reservations", fn = function() return INV.check_reservations() end },
	{ name = "jobs", fn = function() return INV.check_jobs() end },
	{ name = "blackboard", fn = function() return INV.check_blackboard() end },
	{ name = "settings", fn = function() return INV.check_settings() end },
}

function INV.check_all()
	local out = {}
	for _, check in ipairs(INV.ALL) do
		-- Guarded: an invariant that throws must not stop the others from running.
		local ok, problems = pcall(check.fn)
		out[check.name] = (ok and problems) or {}
	end
	return out
end
