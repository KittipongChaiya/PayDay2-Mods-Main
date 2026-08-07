-- Auto Loot Bots :: the decision gate (v5 humanisation)
--
-- Everything the solver decides passes through here before a bot acts on it. The
-- gate is the difference between a crew that computes and a crew that behaves:
--
--   REACTION   an intention must be held for the bot's own reaction time before
--              it is committed to. Changing your mind restarts the clock, so a
--              bot that flip-flops between two options simply stands there for a
--              moment -- which is exactly what a person does.
--   STAGGER    each bot reconsiders on its own period, offset by its own phase,
--              so a crew never re-decides in unison. This is the single biggest
--              contributor to bots reading as machinery: four figures pivoting
--              on the same frame.
--   HESITATION when the best and second-best options are within the bot's margin,
--              the decision is treated as unsettled rather than won by a hair.
--   VARIATION  destinations are loosened within a small radius, so bots converge
--              near a point rather than onto it.
--
-- THE OFF SWITCH IS REAL. With `human_behavior` false -- or `human_intensity` at
-- 0 -- every function here is transparent: no delay, no stagger, no jitter, the
-- same position object handed straight back. A caller wrapped in the gate behaves
-- byte-for-byte as it did in v4. That is asserted by tests, because a
-- humanisation layer that cannot be switched off is not a feature, it is a fork.
--
-- COST OF BEING SLOWER. This layer deliberately makes bots worse at the game:
-- later to react, occasionally indecisive, slightly imprecise. That is the point,
-- and it is why it ships off by default and behind an in-game gate rather than
-- being tuned to "feel right" from a unit test.
--
-- Pure Lua apart from persona lookups and the shared generator.

local ALB = _G.AutoLootBots

ALB.human_gate = ALB.human_gate or {}
local G = ALB.human_gate

-- bot key -> { action, since, window, next_due }
G._state = G._state or {}

--============================================================================
-- the gate's own on/off
--============================================================================

function G:active()
	if not (ALB.settings and ALB.settings.human_behavior) then return false end
	return ((tonumber(ALB.settings.human_intensity) or 0) > 0)
end

function G:_persona(key)
	if ALB.persona then return ALB.persona:of(key) end
	return nil
end

function G:_state_of(key)
	local st = self._state[key]
	if not st then
		st = {}
		self._state[key] = st
	end
	return st
end

--============================================================================
-- hesitation (pure)
--============================================================================

-- Are these two options too close to call?
--
-- Proportional rather than absolute: a five-point gap is a coin toss between two
-- scores of 100 and a landslide between two scores of 6, so the margin has to
-- scale with what is being compared.
function G.hesitates(top, second, threshold)
	if not second or second <= 0 or not top or top <= 0 then return false end
	if (threshold or 0) <= 0 then return false end
	return (top - second) <= top * threshold
end

-- The same question, using the bot's own margin.
function G:dithers(key, top, second)
	if not self:active() then return false end
	local p = self:_persona(key)
	if not p then return false end
	return G.hesitates(top, second, p.hesitation)
end

--============================================================================
-- the reaction window
--============================================================================

-- May `key` act on `action` yet?
--
-- Returns false while the intention is still settling and true once it has been
-- held for the bot's reaction time. A different action resets the timer, so
-- oscillating between two options produces a pause rather than a twitch.
--
-- A zero reaction commits on the very FIRST call, not the second: a one-scan
-- delay at zero intensity would mean the dial never truly reaches off.
function G:propose(key, action, now)
	if not self:active() then return true end
	local p = self:_persona(key)
	if not p then return true end

	local st = self:_state_of(key)
	now = now or 0
	if st.action ~= action then
		st.action = action
		st.since = now
		-- Whether this particular decision gets a double-take is rolled ONCE, when
		-- the intention forms. Re-rolling per scan would make the delay jitter
		-- around instead of holding steady, which reads as stuttering rather than
		-- deliberation.
		local doubled = false
		if p.confirm > 0 and ALB.rng then
			doubled = ALB.rng:stream(tostring(key)):chance(p.confirm)
		end
		st.window = p.reaction * (doubled and 2 or 1)
		if st.window <= 0 then return true end
		return false
	end
	return (now - (st.since or now)) >= (st.window or 0)
end

-- The action `key` is currently settling on, or nil. For diagnostics.
function G:pending(key)
	local st = self._state[key]
	return st and st.action or nil
end

--============================================================================
-- staggered re-evaluation
--============================================================================

-- Should `key` reconsider its choice this scan?
--
-- The first look is always allowed; after that the bot is on its own period,
-- started at its own phase offset so two bots with similar periods do not drift
-- into lockstep.
function G:due(key, now)
	if not self:active() then return true end
	local p = self:_persona(key)
	if not p or p.period <= 0 then return true end

	local st = self:_state_of(key)
	now = now or 0
	if st.next_due == nil then
		-- The first look is free; the SECOND is pushed out by the bot's phase as
		-- well as its period, which is what spreads a crew that all woke up on the
		-- same scan across the cycle. Adding the phase alone would leave a bot with
		-- phase 0 due again immediately.
		st.next_due = now + p.phase + p.period
		return true
	end
	if now >= st.next_due then
		st.next_due = now + p.period
		return true
	end
	return false
end

--============================================================================
-- movement variation
--============================================================================

-- Loosen a destination within the bot's jitter radius, so a crew gathers NEAR a
-- point rather than onto it.
--
-- Height is deliberately never jittered. A horizontal offset that misses the
-- navmesh is recoverable (the caller falls back to the exact position); a
-- vertical one puts a bot inside a floor or off a ledge.
--
-- Returns a real Vector3, because the result is fed to the engine's native
-- navigation lookups, which access-violate on a plain table.
function G:vary(key, pos)
	if not pos then return pos end
	if not self:active() then return pos end
	local p = self:_persona(key)
	if not p or p.jitter <= 0 then return pos end
	local stream = ALB.rng and ALB.rng:stream(tostring(key))
	if not stream then return pos end
	return Vector3(
		stream:jitter(pos.x, p.jitter),
		stream:jitter(pos.y, p.jitter),
		pos.z)
end

--============================================================================
-- lifecycle
--============================================================================

function G:forget(key) self._state[key] = nil end

function G:reset() self._state = {} end

return G
