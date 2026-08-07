-- Auto Loot Bots :: behaviour manager (v3 utility AI)
--
-- Gives idle bots something useful to do beyond looting, chosen by utility.
-- Each behaviour scores itself for a given bot; the highest-scoring runnable,
-- enabled behaviour wins, with hysteresis so bots don't flip-flop between roles.
--
-- SAFETY (per the configured "safe default"): every tactical role only ever acts
-- on a bot that is genuinely idle -- not carrying, not on a loot job, not reviving,
-- not player-commanded, and passing the vanilla availability gate. They only issue
-- gentle repositioning objectives (which yield to threats), never override vanilla
-- combat, and are always outranked by looting and reviving. The v3 roles (assist
-- combat, escort, clear path) are OFF by default; the v4 combat roles (hold_cover,
-- regroup) are ON by default (assist-tuned) but gated on elevated threat, so on a
-- calm heist their utility is 0 and the manager issues nothing -- default behaviour
-- stays effectively identical until a fight actually gets hot. When no tactical
-- role is enabled at all the manager short-circuits and does no work.
--
-- Extension point: ALB.behavior:register_behavior{ id, setting?, passive?,
-- can_run?, utility, act? } adds a new role with no other wiring.

local ALB = _G.AutoLootBots

ALB.behavior = ALB.behavior or ALB.Manager.new("behavior")
local BH = ALB.behavior

BH._behaviors = BH._behaviors or {}   -- ordered descriptors
BH._by_id = BH._by_id or {}
BH._current = BH._current or {}       -- bot_key -> { id }
BH._objective_bots = BH._objective_bots or {} -- bot_key -> unit (we set its objective)
BH._issued = BH._issued or {}         -- bot_key -> { pos, t } of the last order we gave
BH._now = BH._now or 0                -- this scan's time, for the anti-thrash guard

--============================================================================
-- registration + pure selection
--============================================================================

function BH:register_behavior(desc)
	assert(type(desc) == "table" and type(desc.id) == "string", "behaviour needs a string id")
	if self._by_id[desc.id] then return self._by_id[desc.id] end
	self._behaviors[#self._behaviors + 1] = desc
	self._by_id[desc.id] = desc
	return desc
end

-- A behaviour is enabled if its gating setting is on, its own predicate agrees,
-- and -- v5.7 -- nobody else owns the capability it serves.
--
-- THE CAPABILITY GATE IS THE DECOUPLING, expressed in one place. A descriptor
-- declares which capability it is an implementation of; if an external combat AI
-- owns that capability, this descriptor is withdrawn from the contest entirely
-- rather than merely outranked. Withdrawn matters: an outranked behaviour would
-- still run whenever the other mod happened not to act, which is how two systems
-- end up steering one bot a few times a second.
--
-- The gate is per capability, so a provider that owns `engage` and nothing else
-- withdraws nothing here -- Auto Loot Bots has no `engage` behaviour to withdraw,
-- and its survival behaviours keep running. That is the intended outcome.
function BH._enabled(desc)
	if desc.setting and not ALB.settings[desc.setting] then return false end
	if type(desc.enabled) == "function" then
		local ok, res = pcall(desc.enabled)
		if not ok or not res then return false end
	end
	if desc.capability and ALB.combat_ai and ALB.combat_ai.serves then
		local ok, serves = pcall(function() return ALB.combat_ai:serves(desc.capability) end)
		-- Fails OPEN: if the registry cannot be asked, Auto Loot Bots keeps its own
		-- behaviour. The alternative -- a bot that stops taking cover because a
		-- lookup threw -- is far worse than a moment of overlap.
		if ok and not serves then return false end
	end
	return true
end

-- Pick the best behaviour for `bot`. Enabled + can_run + utility>0 required. The
-- currently-running behaviour gets a hysteresis multiplier so a marginal rival
-- can't cause thrashing. Pure: depends only on its arguments (and settings via
-- _enabled).
--
-- Returns the chosen descriptor (with ._u = its raw utility), and -- v5 -- the
-- RAW utility of the runner-up, or nil if there was only one viable option. The
-- runner-up is reported at face value rather than through hysteresis, because
-- the question the humanisation layer asks of it ("were these genuinely close?")
-- is about the options themselves, not about which one happens to be running.
-- Existing callers take only the first value and are unaffected.
function BH.select(behaviors, bot, ctx, current, opts)
	local hyst = (opts and opts.hysteresis) or 1.25
	local best, best_eff, runner_up
	for _, desc in ipairs(behaviors) do
		if BH._enabled(desc) and (not desc.can_run or desc.can_run(bot, ctx)) then
			local u = desc.utility and desc.utility(bot, ctx) or 0
			if u and u > 0 then
				local eff = (current and current.id == desc.id) and (u * hyst) or u
				if not best_eff or eff > best_eff then
					-- The outgoing leader becomes the runner-up.
					if best then runner_up = best._u end
					best_eff = eff
					best = desc
					desc._u = u
				elseif not runner_up or u > runner_up then
					runner_up = u
				end
			end
		end
	end
	return best, runner_up
end

--============================================================================
-- context + driving (engine integration)
--============================================================================

-- True if any non-passive behaviour with a gating setting is switched on. Generic
-- so new tactical roles (v4 combat/stealth behaviours) activate the manager with
-- no edit here; equivalent to the original hard-coded check for the v3 roles.
function BH:_any_tactical_enabled()
	for _, desc in ipairs(self._behaviors) do
		if not desc.passive and desc.setting and ALB.settings[desc.setting] then
			return true
		end
	end
	return false
end

-- v5: the same context, read from the world model's single fused snapshot rather
-- than re-querying the group AI here. The two paths below are deliberately
-- equivalent -- the fallback reproduces the v4 gathering exactly -- so the
-- behaviour manager keeps working unchanged when the world model is switched off
-- or absent. It is a consumer of perception, never a dependant of it.
function BH:_build_ctx_from_world(t, snap)
	return {
		now = t,
		loud = snap.loud,
		allies = snap.team.allies,
		players = snap.team.players,
		downed = snap.team.downed,
		has_loot_work = snap.loot.has_work,
		stuck_positions = {},
		world = snap,
	}
end

function BH:_build_ctx_legacy(t)
	local ctx = { now = t, loud = true, downed = {}, allies = {}, players = {}, has_loot_work = false, stuck_positions = {} }
	local gstate = managers.groupai and managers.groupai:state()
	if gstate then
		if gstate.whisper_mode then ctx.loud = not gstate:whisper_mode() end
		if gstate.all_char_criminals then
			for _, e in pairs(gstate:all_char_criminals()) do
				if e and ALB.util.is_alive(e.unit) then ctx.allies[#ctx.allies + 1] = e.unit end
			end
		end
		if gstate.all_player_criminals then
			for _, e in pairs(gstate:all_player_criminals()) do
				if e and ALB.util.is_alive(e.unit) then ctx.players[#ctx.players + 1] = e.unit end
			end
		end
	end
	ctx.downed = ALB.priorities:downed_allies()
	ctx.has_loot_work = (#ALB.bags.find_loose() > 0)
	return ctx
end

function BH:_build_ctx(t)
	local ctx
	-- `in_heist` distinguishes a real snapshot from the empty one the world model
	-- hands out before its first tick; falling back on the empty one would make
	-- every behaviour see an abandoned map.
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if snap and snap.in_heist then
		ctx = self:_build_ctx_from_world(t, snap)
	else
		ctx = self:_build_ctx_legacy(t)
	end
	-- Stuck positions are navigation's own bookkeeping, not part of the world
	-- snapshot, so they are read the same way on both paths.
	if ALB.navigation and ALB.navigation.recent_stuck_positions then
		ctx.stuck_positions = ALB.navigation:recent_stuck_positions(t, ALB.C.behavior_stuck_recent or 4.0)
	end
	return ctx
end

-- Issue a gentle repositioning objective toward `pos`. Tagged alb_behavior (NOT
-- alb_job) so the loot scheduler still sees the bot as available and preempts it
-- the moment loot work appears. Yields to close threats and respects the vanilla
-- availability gate, so it never overrides combat or a player order.
-- True while the bot is still carrying an objective WE set. Anything else -- a
-- player order, a vanilla combat objective, nothing at all -- means our previous
-- order is gone and the guard below must not pretend it is still in effect.
function BH:_holds_our_objective(bot)
	local ok, obj = pcall(function() return ALB.bots.current_objective(bot) end)
	return (ok and obj and obj.alb_behavior) and true or false
end

-- Should this order be withheld because the bot is already carrying it out?
--
-- THIS IS THE STUTTER FIX. _drive calls the winning behaviour's act() on every
-- scan, and act() lands here -- so v4 replaced the bot's objective four or five
-- times a second while that objective carried an action_duration of 2.0. The
-- bot's current action was cancelled and restarted before it could ever finish,
-- which is precisely what start-stop walking and broken firing bursts look like.
--
-- Two reasons to withhold, and one hard reason not to:
--   * the bot is already standing at the destination -- ordering it to where it
--     is interrupts it for nothing;
--   * it is already on its way somewhere within a short distance of the new
--     point. The cover target drifts a little every scan as the crew shuffles,
--     and chasing that drift is the loop being fixed.
--   * BUT if our objective is gone (combat, a player order) the order must be
--     re-issued at once, however recent the last one was.
function BH:_should_hold(bot, key, pos, now)
	local prev = self._issued[key]
	local arrive = ALB.C.behavior_reposition_arrive or 300
	local okp, bpos = pcall(function() return bot:position() end)
	if okp and bpos and mvector3.distance(bpos, pos) <= arrive then
		return true
	end
	if not prev then return false end
	if not self:_holds_our_objective(bot) then return false end
	if (now - prev.t) >= (ALB.C.behavior_reissue_hold or 4.0) then return false end
	return mvector3.distance(prev.pos, pos) <= (ALB.C.behavior_reissue_move or 400)
end

-- `opts.haste` ("walk" | "run") and `opts.pose` override the gentle defaults.
-- Combat roles run: slow-walking to cover under fire both looks wrong and keeps
-- the bot in the open longer. The v3 roles pass nothing and are unchanged.
function BH:_reposition(bot, pos, opts)
	opts = opts or {}
	local key = bot:key()
	-- `now` comes from the scan context via _drive, so the guard has a clock
	-- without every behaviour having to thread one through _reposition.
	local now = opts.now or self._now or 0

	if self:_should_hold(bot, key, pos, now) then
		-- Already doing this. Reported as success: the behaviour is in effect, it
		-- simply did not need re-stating.
		return true
	end

	-- v5: loosen the destination within the bot's own radius, so a crew gathers
	-- NEAR a point rather than stacking onto it. A jittered point can land off the
	-- navmesh, so a failed lookup retries the exact position -- otherwise
	-- humanisation would silently stop bots repositioning at all. Transparent when
	-- the gate is inactive: `vary` hands the same object straight back, and the
	-- second lookup never happens.
	local target = ALB.human_gate and ALB.human_gate:vary(key, pos) or pos
	local nd = ALB.nav.data_from_pos(target)
	-- `requested` is the point whose lookup actually succeeded. It matters below:
	-- if the offset was unreachable we must not keep its coordinates, or the bot
	-- gets sent off the mesh.
	local requested = target
	if not nd and target ~= pos then
		nd = ALB.nav.data_from_pos(pos)
		requested = pos
	end
	if not nd then return false end

	-- NAVMESH CENTRE SNAPPING -- keep the horizontal position we asked for and take
	-- only the floor height from the mesh. v5.7 moved the rule itself into
	-- nav/placement.lua, because the interaction driver had independently written a
	-- second copy of it: see the note on placement.mesh_point.
	local dest = ALB.placement.mesh_point(requested, nd)
	if not dest then return false end
	local obj = {
		type = "free",
		haste = opts.haste or "walk",
		pose = opts.pose or "stand",
		path_ahead = true,
		nav_seg = nd.nav_seg,
		area = nd.area,
		pos = dest,
		interrupt_dis = ALB.C.pickup_interrupt_dis,
		interrupt_health = ALB.C.carry_interrupt_health,
		action_duration = ALB.C.behavior_reposition_duration or 2.0,
		destroy_clbk_key = false,
		alb_behavior = true,
	}
	local brain = bot:brain()
	if brain.is_available_for_assignment then
		local ok, avail = pcall(function() return brain:is_available_for_assignment(obj) end)
		if ok and not avail then return false end
	end
	ALB.util.try(function() brain:set_objective(obj) end, "behaviour reposition")
	-- Remember where we sent it, as a Vector3 COPY: this is compared with
	-- mvector3.distance next scan (which access-violates on a plain table), and
	-- aliasing the caller's vector would let the record change underneath us.
	self._issued[key] = { pos = Vector3(dest.x, dest.y, dest.z), t = now }
	return true
end

function BH:_release(bot, key)
	key = key or bot:key()
	if self._objective_bots[key] then
		if ALB.util.is_alive(bot) then
			local obj = ALB.bots.current_objective(bot)
			if obj and obj.alb_behavior then
				ALB.util.try(function() bot:brain():set_objective(nil) end, "behaviour release")
			end
		end
		self._objective_bots[key] = nil
	end
	-- Forget the order either way: a bot we are no longer driving must not be
	-- held by a stale record if it comes back.
	self._issued[key] = nil
end

-- Is this bot being driven by somebody else? Guarded: bot keys are engine
-- userdata, and a lookup that raises inside the tick would silently stop the
-- whole behaviour layer.
function BH:_suspended(bot_key)
	local SUS = ALB.suspension
	if not (SUS and SUS.is_suspended) then return false end
	local ok, yes = pcall(function() return SUS:is_suspended(bot_key) end)
	return (ok and yes) and true or false
end

function BH:_drive(bot, ctx)
	local key = bot:key()
	self._now = ctx.now or 0
	-- v5 humanisation. Every branch below is transparent when the gate is
	-- inactive (switched off, or intensity 0), so the v4 path is unchanged.
	local gate = ALB.human_gate
	local humanised = gate and gate:active()

	-- Not this bot's scan to reconsider. It carries on doing whatever it was
	-- doing -- deliberately NOT re-selecting, so a crew never re-decides in
	-- unison. This is the biggest single contributor to bots reading as
	-- machinery.
	if humanised and not gate:due(key, ctx.now) then return end

	local chosen, runner_up = BH.select(self._behaviors, bot, ctx, self._current[key],
		{ hysteresis = ALB.C.behavior_hysteresis })
	-- No behaviour, or a passive one (loot/revive/wait handled elsewhere): make
	-- sure we aren't holding the bot on a stale behaviour objective, then leave it.
	if not chosen or chosen.passive then
		self._current[key] = chosen and { id = chosen.id } or nil
		self:_release(bot, key)
		if gate then gate:forget(key) end
		return
	end

	if humanised then
		-- Two options within this bot's margin is a coin toss, not a decision.
		-- Returning without acting leaves it on its current objective, which is
		-- what a person does while making up their mind.
		if gate:dithers(key, chosen._u, runner_up) then return end
		-- The intention has to be held for the bot's reaction time. Note that
		-- _current is NOT updated until the decision is committed, so hysteresis
		-- keeps anchoring on what the bot is actually doing rather than on what it
		-- is thinking about.
		if not gate:propose(key, chosen.id, ctx.now) then return end
	end

	self._current[key] = { id = chosen.id }
	local acted = chosen.act and ALB.util.try(function() return chosen.act(bot, ctx) end, "behaviour act")
	if acted then
		self._objective_bots[key] = bot
	else
		self:_release(bot, key)
	end
end

-- Clear behaviour objectives from bots we were driving that are no longer idle
-- candidates (they took a loot job, went down, etc.). Never stomps a non-behaviour
-- objective (the alb_behavior tag guards that).
function BH:_cleanup(seen)
	for key, bot in pairs(self._objective_bots) do
		if not seen[key] then
			self:_release(bot, key)
			self._current[key] = nil
		end
	end
end

function BH:tick(t)
	-- Zero work (and identical to pre-v3 behaviour) unless a tactical behaviour is
	-- switched on. Still release any lingering objectives if one was just disabled.
	if not self:_any_tactical_enabled() then
		if next(self._objective_bots) then self:_cleanup({}) end
		return
	end
	local idle = ALB.bots.available()
	if #idle == 0 then
		if next(self._objective_bots) then self:_cleanup({}) end
		return
	end
	local ctx = self:_build_ctx(t)
	local seen = {}
	for _, bot in ipairs(idle) do
		local key = bot:key()
		seen[key] = true
		-- v5.7: never drive a bot whose logistics are suspended, and release the
		-- behaviour objective we were holding it on. This is the one place that
		-- clears an objective on suspension, and it is the right one: a reposition
		-- order actively holds an IDLE bot at a spot of our choosing, so leaving it
		-- in place would have Auto Loot Bots and the combat AI steering the same
		-- bot at once. A loot objective is different -- it represents work in
		-- progress, and is left exactly as it is.
		if self:_suspended(key) then
			self:_release(bot, key)
			self._current[key] = nil
		else
			ALB.util.try(function() self:_drive(bot, ctx) end, "behaviour drive")
		end
	end
	self:_cleanup(seen)
end

function BH:current_role(bot_key)
	local c = self._current[bot_key]
	return c and c.id or nil
end

-- v5: personas and gate timing are per-heist state derived from that heist's
-- seed, so both are dropped at the boundary. Doing it here rather than in the
-- controller keeps the humanisation lifecycle next to the layer that uses it.
function BH:_reset_humanisation()
	if ALB.human_gate then ALB.human_gate:reset() end
	if ALB.persona then ALB.persona:reset() end
end

function BH:on_start()
	self._current = {}
	self._objective_bots = {}
	self._issued = {}
	self:_reset_humanisation()
end

function BH:on_stop()
	for key, bot in pairs(self._objective_bots) do
		self:_release(bot, key)
	end
	self._current = {}
	self._objective_bots = {}
	self._issued = {}
	self:_reset_humanisation()
end

if ALB.registry then ALB.registry:register(BH) end
