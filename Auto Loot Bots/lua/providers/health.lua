-- Auto Loot Bots :: combat provider health (v5.7)
--
-- WHAT REPLACED THE TIMEOUT. The first design gave a provider a fixed budget --
-- hold the crew for forty-five seconds and we take them back. That is the wrong
-- measurement twice over: a provider genuinely fighting for a minute is punished,
-- and a provider that crashed in its first second is not noticed for forty-four.
-- Wall-clock time says nothing about whether the other mod is still there.
--
-- So a provider says so itself. It calls heartbeat() periodically; this module
-- records when, and how each capability it owns is doing. Silence past the
-- configured timeout is the signal -- and unlike a duration budget, silence means
-- exactly one thing.
--
-- WHAT IS COUNTED, and why each exists:
--
--   BEATS       liveness. Nothing else can distinguish "busy" from "gone".
--   STRIKES     consecutive throwing callbacks. A mod that errors every time we
--               call it is broken even while it beats happily.
--   VIOLATIONS  breaches Auto Loot Bots can actually observe -- holding a bot far
--               past any plausible fight, most of all. Detected, not assumed.
--   CLEAN BEATS beats since the last failure, for the lifecycle's probation.
--   CAPABILITY  per-capability health, so a provider that can still fight but has
--   HEALTH      stopped being able to retreat degrades exactly that one.
--
-- THE BUILT-IN PROVIDER IS EXEMPT, and honestly so: it is this mod's own code,
-- running in this mod's own tick. A heartbeat from ourselves to ourselves would
-- measure nothing and could only ever fail spuriously.
--
-- Pure Lua: no engine access, so every path here is unit-tested headless.

local ALB = _G.AutoLootBots

ALB.provider_health = ALB.provider_health or {}
local HL = ALB.provider_health

HL._records = HL._records or {}   -- provider id -> record

local function record_for(id)
	local rec = HL._records[id]
	if not rec then
		rec = {
			last_beat = nil, beats = 0, clean_beats = 0,
			strikes = 0, violation = nil, capabilities = {},
		}
		HL._records[id] = rec
	end
	return rec
end

--============================================================================
-- heartbeats
--============================================================================

-- Record a heartbeat.
--
-- `info.capabilities` is an optional map of capability name -> health string. A
-- capability reported as anything other than "ok" is treated as degraded and
-- handed back to the built-in provider on the next ownership pass, while the
-- provider keeps everything else. That is what makes a partial failure partial.
function HL:beat(id, now, info)
	if id == nil then return false end
	local rec = record_for(id)
	rec.last_beat = now or 0
	rec.beats = rec.beats + 1
	rec.clean_beats = rec.clean_beats + 1
	-- A beat is evidence the mod is running, not evidence its callbacks work, so
	-- strikes are cleared by a working CALL (see `call`), never by a beat.
	if info and type(info.capabilities) == "table" then
		for cap, health in pairs(info.capabilities) do
			rec.capabilities[cap] = tostring(health)
		end
	end
	return true
end

function HL:last_beat(id)
	local rec = HL._records[id]
	return rec and rec.last_beat or nil
end

function HL:beats(id)
	local rec = HL._records[id]
	return rec and rec.beats or 0
end

-- Has this provider been heard from recently enough?
--
-- A provider that has NEVER beaten is fresh until the timeout elapses from the
-- reference point the caller supplies -- otherwise a provider would be declared
-- dead in the same scan it registered, before it ever had a chance to speak.
function HL:fresh(id, now, timeout, since)
	if id == ALB.provider_contract.BUILTIN_ID then return true end
	local rec = HL._records[id]
	local last = rec and rec.last_beat
	if last == nil then last = since end
	if last == nil then return true end
	return ((now or 0) - last) <= (timeout or 0)
end

-- How long since this provider was last heard from, or nil if never.
function HL:silence(id, now)
	local last = self:last_beat(id)
	if last == nil then return nil end
	return (now or 0) - last
end

--============================================================================
-- capability health
--============================================================================

-- "ok" unless the provider itself said otherwise.
function HL:capability_health(id, capability)
	local rec = HL._records[id]
	local reported = rec and rec.capabilities[capability]
	return reported or "ok"
end

function HL:capability_ok(id, capability)
	return self:capability_health(id, capability) == "ok"
end

--============================================================================
-- strikes and violations
--============================================================================

-- Call a provider callback safely, counting the result.
--
-- Returns (ok, result). A throwing callback is a strike; a working one clears the
-- count, because what matters is CONSECUTIVE failure -- one bad frame during a
-- level transition should not condemn a mod that works the rest of the time.
--
-- Every path from Auto Loot Bots into another mod goes through here. There is no
-- second, unguarded route, which is what makes the strike count meaningful.
function HL:call(provider, name, ...)
	if type(provider) ~= "table" then return false, nil end
	local fn = provider[name]
	if type(fn) ~= "function" then return true, nil end   -- absent is allowed
	local ok, res = pcall(fn, ...)
	if ok then
		self:clear_strikes(provider.id)
		return true, res
	end
	local n = self:strike(provider.id)
	ALB.logger:warn(ALB.logger.SUB.combat, nil,
		"combat provider '%s' threw from %s (strike %d): %s",
		tostring(provider.id), tostring(name), n, tostring(res))
	return false, nil
end

function HL:strike(id)
	local rec = record_for(id)
	rec.strikes = rec.strikes + 1
	return rec.strikes
end

function HL:strikes(id)
	local rec = HL._records[id]
	return rec and rec.strikes or 0
end

function HL:clear_strikes(id)
	local rec = HL._records[id]
	if rec then rec.strikes = 0 end
end

-- Record a breach of the contract. Unlike a strike this is not a count: one
-- observed breach is enough, and it stands until explicitly cleared.
function HL:violate(id, reason)
	local rec = record_for(id)
	rec.violation = tostring(reason or "unspecified")
	return rec.violation
end

function HL:violation(id)
	local rec = HL._records[id]
	return rec and rec.violation or nil
end

function HL:clear_violation(id)
	local rec = HL._records[id]
	if rec then rec.violation = nil end
end

--============================================================================
-- probation accounting
--============================================================================

-- Beats served since the last failure. The lifecycle requires a run of these
-- before a recovered provider is trusted with ownership again.
function HL:clean_beats(id)
	local rec = HL._records[id]
	return rec and rec.clean_beats or 0
end

-- A provider just failed: its probation starts from zero, and its per-capability
-- reports are dropped. Stale health from before a crash says nothing useful about
-- what the mod can do now.
function HL:note_failure(id)
	local rec = record_for(id)
	rec.clean_beats = 0
	rec.capabilities = {}
end

--============================================================================
-- lifecycle plumbing
--============================================================================

function HL:forget(id)
	if id ~= nil then HL._records[id] = nil end
end

function HL:reset()
	HL._records = {}
end

-- Plain rows for the diagnostics dump: strings and numbers only.
function HL:status(now)
	local out = {}
	for id, rec in pairs(HL._records) do
		out[#out + 1] = {
			provider = tostring(id),
			beats = rec.beats,
			silence = rec.last_beat and ((now or 0) - rec.last_beat) or nil,
			strikes = rec.strikes,
			clean_beats = rec.clean_beats,
			violation = rec.violation,
		}
	end
	table.sort(out, function(a, b) return a.provider < b.provider end)
	return out
end

return HL
