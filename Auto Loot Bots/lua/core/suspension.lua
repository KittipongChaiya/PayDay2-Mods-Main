-- Auto Loot Bots :: logistics suspension (v5.7 core)
--
-- WHAT THIS IS FOR. When an external combat AI takes a bot into a fight, Auto Loot
-- Bots must stop driving that bot -- but it must NOT forget what the bot was
-- doing. The bag stays linked, the reservation stays held, the interaction stays
-- claimed, and when the fight ends the same unfinished work resumes. Suspension is
-- the mechanism for "stop driving, keep everything".
--
-- THIS IS NOT A NEW IDEA IN THIS CODEBASE. priorities.lua has suspended loot jobs
-- for a revive since v1: clear the objective, keep the job, let the higher-priority
-- duty happen, resume afterwards. What v5.7 adds is a general, reference-counted
-- version of that with an explicit resume point, so something outside the mod can
-- ask for it and something outside the mod can be trusted to give it back.
--
-- REFERENCE COUNTING, NOT A FLAG. Two requesters can suspend the same bot for
-- different reasons, and the first one to finish must not resume it out from under
-- the second. Each request returns a token; the bot resumes when the last token
-- is released.
--
-- TOKENS CARRY THEIR OWNER. Every token records which provider asked. That is what
-- makes revocation possible: when a provider stops heartbeating, exactly its
-- tokens are released and every other requester's suspension is left alone.
--
-- RESUME POINTS ARE COMPUTED, NOT REMEMBERED. A snapshot taken at suspend time
-- goes stale -- a player may secure the bag, the drill may finish, the bot may go
-- down. Instead each subsystem registers a source, and the resume point is read
-- live whenever it is asked for. It is therefore always a description of what the
-- bot would do NOW, which is the only version that is safe to act on.
--
-- WHY core/ AND NOT A MANAGER. It holds coordination state, exactly like
-- core/blackboard.lua, and every consumer reads it live. It has no tick, and
-- deliberately no timeout of its own: nothing here expires a suspension, because
-- deciding when a suspension has gone on too long requires knowing whether the
-- requester is still alive -- which is the health monitor's job, not this file's.
--
-- Pure Lua: it loads and runs under the headless harness with no engine present.

local ALB = _G.AutoLootBots

ALB.suspension = ALB.suspension or {}
local SU = ALB.suspension

-- The scope every bot shares. A crew-wide suspension stops the whole logistics
-- layer without needing a token per bot -- and without having to know the roster.
SU.CREW = "crew"

SU.EVENT = {
	SUSPENDED = "alb_logistics_suspended",
	RESUMED = "alb_logistics_resumed",
}

SU._tokens = SU._tokens or {}        -- token id -> { id, scope, reason, provider, since }
SU._by_scope = SU._by_scope or {}    -- scope -> { [token id] = true }
SU._depth = SU._depth or {}          -- scope -> live token count
SU._next_id = SU._next_id or 0
SU._sources = SU._sources or {}      -- ordered { id, fn } resume-point probes
SU._source_ids = SU._source_ids or {}

--============================================================================
-- resume-point sources
--============================================================================

-- Register a probe that describes what `bot_key` is in the middle of.
--
-- `fn(bot_key)` returns a plain table (see the shapes in docs/COMBAT-API.md) or
-- nil when this subsystem has nothing for that bot. Registration is idempotent by
-- id and ORDERED: the first source to answer wins, so the subsystem registered
-- first is the one whose work is considered primary.
--
-- Inverted this way round on purpose. Suspension lives in core/ and must not know
-- that loot jobs or interactions exist; the subsystems that own that state declare
-- it themselves, which is the same shape as the interaction driver's definitions
-- and the behaviour manager's descriptors.
function SU:register_source(id, fn)
	if type(id) ~= "string" or id == "" then return false end
	if type(fn) ~= "function" then return false end
	local pos = self._source_ids[id]
	if pos then
		self._sources[pos].fn = fn
		return true
	end
	self._sources[#self._sources + 1] = { id = id, fn = fn }
	self._source_ids[id] = #self._sources
	return true
end

-- What `bot_key` is in the middle of, right now.
--
-- Always returns a table -- `{ kind = "idle" }` when nothing claims the bot -- so
-- a caller never has to nil-check before reading `.kind`. A source that throws is
-- skipped rather than allowed to take the answer down with it: a broken probe
-- costs its own subsystem's detail, not the whole resume point.
function SU:resume_point(bot_key)
	if bot_key == nil then return { kind = "idle" } end
	for i = 1, #self._sources do
		local ok, point = pcall(self._sources[i].fn, bot_key)
		if ok and type(point) == "table" and point.kind then
			return point
		end
	end
	return { kind = "idle" }
end

--============================================================================
-- requesting and releasing
--============================================================================

local function emit(name, data)
	if ALB.events and ALB.events.emit then ALB.events:emit(name, data) end
end

function SU:_next_token_id()
	self._next_id = self._next_id + 1
	return self._next_id
end

-- Suspend logistics for `scope` -- a bot key, or SU.CREW for the whole crew.
--
-- Returns a token, or nil for an invalid scope. `opts.reason` names why (it ends
-- up in the log and the diagnostics dump), `opts.provider` records who asked, and
-- `opts.now` timestamps it.
function SU:request(scope, opts)
	if scope == nil then return nil end
	opts = opts or {}
	local token = {
		id = self:_next_token_id(),
		scope = scope,
		reason = tostring(opts.reason or "unspecified"),
		provider = opts.provider,
		since = opts.now or 0,
	}
	self._tokens[token.id] = token
	local set = self._by_scope[scope]
	if not set then
		set = {}
		self._by_scope[scope] = set
	end
	set[token.id] = true
	local depth = (self._depth[scope] or 0) + 1
	self._depth[scope] = depth

	-- Announce the TRANSITION, not the token. A second requester suspending an
	-- already-suspended bot has not changed anything anyone downstream cares about.
	if depth == 1 then
		emit(SU.EVENT.SUSPENDED, {
			scope = scope, reason = token.reason, provider = token.provider,
			resume_point = self:resume_point(scope ~= SU.CREW and scope or nil),
			t = token.since,
		})
	end
	return token
end

-- Release a token. Returns true when the token existed and was live.
function SU:release(token, now)
	if type(token) ~= "table" or token.id == nil then return false end
	local live = self._tokens[token.id]
	if not live then return false end
	self._tokens[token.id] = nil

	local scope = live.scope
	local set = self._by_scope[scope]
	if set then
		set[token.id] = nil
		if next(set) == nil then self._by_scope[scope] = nil end
	end
	local depth = (self._depth[scope] or 1) - 1
	if depth <= 0 then
		self._depth[scope] = nil
		emit(SU.EVENT.RESUMED, {
			scope = scope, reason = live.reason, provider = live.provider,
			held = (now or live.since) - live.since,
			resume_point = self:resume_point(scope ~= SU.CREW and scope or nil),
			t = now or 0,
		})
	else
		self._depth[scope] = depth
	end
	return true
end

-- Release every token held by `provider_id`. This is what makes revocation safe:
-- a provider that stopped answering loses exactly its own holds, and a suspension
-- some other requester is relying on is untouched.
--
-- Returns how many were released.
function SU:release_by_provider(provider_id, now)
	if provider_id == nil then return 0 end
	local doomed = {}
	for _, token in pairs(self._tokens) do
		if token.provider == provider_id then doomed[#doomed + 1] = token end
	end
	local n = 0
	for i = 1, #doomed do
		if self:release(doomed[i], now) then n = n + 1 end
	end
	return n
end

-- Release everything. Used at heist teardown, and as the last step of any
-- shutdown path -- a suspension that outlives the thing that asked for it would
-- leave bots standing still with bags in their hands.
function SU:release_all(now)
	local doomed = {}
	for _, token in pairs(self._tokens) do doomed[#doomed + 1] = token end
	local n = 0
	for i = 1, #doomed do
		if self:release(doomed[i], now) then n = n + 1 end
	end
	return n
end

--============================================================================
-- queries
--============================================================================

-- Is this bot's logistics suspended? Returns the flag and, when true, the reason
-- and the provider that asked -- so a log line can always name who is responsible.
--
-- A crew-wide suspension covers every bot, which is checked first: it is the
-- cheaper lookup and the broader claim.
function SU:is_suspended(bot_key)
	if (self._depth[SU.CREW] or 0) > 0 then
		local token = self:_first_token(SU.CREW)
		return true, token and token.reason or "crew", token and token.provider
	end
	if bot_key == nil then return false end
	if (self._depth[bot_key] or 0) > 0 then
		local token = self:_first_token(bot_key)
		return true, token and token.reason or "bot", token and token.provider
	end
	return false
end

-- The oldest live token for a scope. Oldest rather than arbitrary, so the reason
-- reported is the one that actually started the suspension; ordering is over
-- numeric token ids, never over the scope keys (which are engine userdata).
function SU:_first_token(scope)
	local set = self._by_scope[scope]
	if not set then return nil end
	local best
	for id in pairs(set) do
		if not best or id < best then best = id end
	end
	return best and self._tokens[best] or nil
end

-- When the current suspension of `scope` began, or nil if it is not suspended.
-- The health monitor uses this to spot a provider holding work far too long.
function SU:since(scope)
	local token = self:_first_token(scope)
	return token and token.since or nil
end

function SU:depth(scope) return self._depth[scope] or 0 end

function SU:count()
	local n = 0
	for _ in pairs(self._tokens) do n = n + 1 end
	return n
end

function SU:any() return next(self._tokens) ~= nil end

-- Every live token, as plain rows for the diagnostics dump. Strings and numbers
-- only: a dump that crashes on a userdata is a dump nobody gets to read.
function SU:status(now)
	local out = {}
	for _, token in pairs(self._tokens) do
		out[#out + 1] = {
			id = token.id,
			scope = tostring(token.scope),
			reason = token.reason,
			provider = token.provider and tostring(token.provider) or nil,
			age = (now or 0) - (token.since or 0),
		}
	end
	table.sort(out, function(a, b) return a.id < b.id end)
	return out
end

function SU:describe()
	local n = self:count()
	if n == 0 then return "nothing suspended" end
	local scopes = 0
	for _ in pairs(self._depth) do scopes = scopes + 1 end
	return string.format("%d token(s) over %d scope(s)", n, scopes)
end

-- Drop every token WITHOUT emitting resume events. Used only at heist boundaries,
-- where the whole world is being torn down and there is nothing left to resume
-- into. Everywhere else, release_all is the correct call -- it tells listeners.
function SU:reset()
	self._tokens = {}
	self._by_scope = {}
	self._depth = {}
	self._next_id = 0
end

return SU
