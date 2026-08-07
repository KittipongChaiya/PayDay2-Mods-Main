-- Auto Loot Bots :: interaction driver (v5 execution)
--
-- Runs the state machine in interaction/fsm.lua against real targets, and is the
-- registration point for every kind of object a bot can be sent to work on.
--
-- A DEFINITION IS THE WHOLE INTEGRATION. A module contributes one table and gets
-- reservation, pathing, phase timeouts, failover, cooldowns, cleanup and
-- telemetry for free:
--
--   ALB.interaction:register_definition{
--     id             unique string
--     enabled        fn() -> bool                  (optional; default enabled)
--     discover       fn(ctx) -> list of targets
--     interaction_pos fn(target) -> position       (or set in_place = true)
--     in_place       bool -- the bot acts where it stands; no travel at all
--     exists         fn(target) -> bool
--     still_needed   fn(target, now) -> bool
--     can_interact   fn(bot, target) -> bool
--     begin          fn(bot, target, inst, now) -> bool
--     interaction_done fn(inst, now) -> bool
--     range          number  (arrival radius; default ALB.C.interaction_range)
--     cfg            table   (FSM timeout overrides)
--   }
--
-- WHY A SECOND ASSIGNMENT PATH ALONGSIDE THE COORDINATOR. The coordinator prices
-- and matches work optimally but executes it as a fire-and-forget objective. This
-- driver is the opposite: assignment is simply nearest-eligible, and everything
-- it adds is about EXECUTION being observable and bounded. The two are
-- complementary, and the goal arbiter still decides how many bots the whole
-- non-loot category gets.
--
-- THINGS THAT ARE GUARANTEED, because each was a way v4 could strand a target:
--   * one owner per target, through the shared blackboard claim;
--   * the claim is released on EVERY terminal -- success, failure, timeout, or
--     the bot going down -- so a target cannot be locked by a dead instance;
--   * a target whose attempt failed goes on cooldown, so the crew does not
--     immediately re-send somebody to fail the same way;
--   * the bot's objective is cleared when we are done with it, so it returns to
--     the loot pool rather than standing where it was left;
--   * every terminal is counted by reason, so "why do drills not get fixed" has
--     an answer in the debug dump.
--
-- Ordering is by NUMERIC distance only. Engine keys are userdata with no `<`
-- operator, and sorting them raises inside a pcall-guarded tick -- which shows up
-- as this manager silently doing nothing forever.

local ALB = _G.AutoLootBots

ALB.interaction = ALB.interaction or (ALB.Manager and ALB.Manager.new("interaction"))
	or { name = "interaction", enabled = true }
local IN = ALB.interaction

local FSM = nil   -- resolved lazily: fsm.lua loads before this, but stay defensive

IN._defs = IN._defs or {}          -- ordered definitions
IN._by_id = IN._by_id or {}
IN._instances = IN._instances or {} -- target key -> instance
IN._cooldown = IN._cooldown or {}   -- target key -> expiry time
IN._telemetry = IN._telemetry or {} -- reason -> count
IN._next_id = IN._next_id or 0

local REQUIRED = { "discover", "exists", "still_needed", "can_interact",
	"begin", "interaction_done" }

--============================================================================
-- registration
--============================================================================

-- Register (or replace, idempotent by id) an interaction definition. A definition
-- missing a required function is rejected outright rather than half-registered:
-- a partial definition would fail deep inside a state transition, where the
-- symptom is a stuck bot rather than a clear error.
function IN:register_definition(def)
	if type(def) ~= "table" or type(def.id) ~= "string" or def.id == "" then return nil end
	for _, name in ipairs(REQUIRED) do
		if type(def[name]) ~= "function" then
			ALB.logger:warn(ALB.logger.SUB.tasks, nil,
				"interaction definition '%s' rejected: missing %s", def.id, name)
			return nil
		end
	end
	if not def.in_place and type(def.interaction_pos) ~= "function" then
		ALB.logger:warn(ALB.logger.SUB.tasks, nil,
			"interaction definition '%s' rejected: needs interaction_pos or in_place", def.id)
		return nil
	end
	if self._by_id[def.id] then
		for i, d in ipairs(self._defs) do
			if d.id == def.id then self._defs[i] = def break end
		end
	else
		self._defs[#self._defs + 1] = def
	end
	self._by_id[def.id] = def
	return def
end

function IN:definition(id) return self._by_id[id] end
function IN:count() return #self._defs end

local function def_enabled(def)
	if type(def.enabled) ~= "function" then return true end
	local ok, res = pcall(def.enabled)
	return (ok and res) and true or false
end

--============================================================================
-- pure helpers
--============================================================================

-- Bots that may work on `target`, nearest first.
--
-- The sort key is a NUMBER computed here; nothing engine-owned is ever ordered.
-- A bot whose position or predicate throws is dropped rather than allowed to
-- abort the whole selection.
function IN.eligible(bots, target, def, pos)
	local scored = {}
	for i = 1, #bots do
		local bot = bots[i]
		local ok, allowed = pcall(def.can_interact, bot, target)
		if ok and allowed then
			local d = 0
			if pos then
				local okp, bp = pcall(function() return bot:position() end)
				if okp and bp then
					local okd, dist = pcall(function() return mvector3.distance(bp, pos) end)
					d = (okd and dist) or math.huge
				else
					d = math.huge
				end
			end
			if d < math.huge then scored[#scored + 1] = { bot = bot, d = d } end
		end
	end
	table.sort(scored, function(a, b) return a.d < b.d end)
	local out = {}
	for i = 1, #scored do out[i] = scored[i].bot end
	return out
end

function IN:_set_cooldown(key, now)
	self._cooldown[key] = (now or 0) + ((ALB.C and ALB.C.interaction_cooldown) or 5)
end

function IN:in_cooldown(key, now)
	local until_t = self._cooldown[key]
	return until_t ~= nil and until_t >= (now or 0)
end

function IN:record(reason)
	local r = tostring(reason or "unknown")
	self._telemetry[r] = (self._telemetry[r] or 0) + 1
end

function IN:telemetry()
	local out = {}
	for reason, n in pairs(self._telemetry) do out[reason] = n end
	return out
end

--============================================================================
-- observation + execution
--============================================================================

local function target_key(target)
	if type(target) == "table" and target.key ~= nil then return target.key end
	return target
end

-- Can this bot still be driven? A downed bot is still `alive`, which is why the
-- incapacitated and player-commanded checks are here too -- a bot the player has
-- taken control of must not keep a reservation.
function IN:_bot_valid(bot)
	local ok, valid = pcall(function()
		if not ALB.util.is_alive(bot) then return false end
		if ALB.bots.is_incapacitated(bot) then return false end
		if ALB.bots.is_player_commanded(bot) then return false end
		return true
	end)
	return (ok and valid) and true or false
end

function IN:_at_position(inst, now)
	local def = inst.def
	if def.in_place then return true end
	local ok, near = pcall(function()
		local bp = inst.bot:position()
		local tp = def.interaction_pos(inst.target)
		if not tp then return false end
		local range = def.range or (ALB.C and ALB.C.interaction_range) or 200
		return mvector3.distance(bp, tp) <= range
	end)
	return (ok and near) and true or false
end

-- Whether a bot could path to this target at all. An in-place interaction is
-- reachable by definition -- the bot acts where it stands.
function IN:_reachable(def, target)
	if def.in_place then return true end
	local ok, res = pcall(function()
		local p = def.interaction_pos(target)
		if not p then return false end
		return ALB.nav and ALB.nav.data_from_pos(p) ~= nil
	end)
	return (ok and res) and true or false
end

local function guarded(fn, fallback, ...)
	local ok, res = pcall(fn, ...)
	if not ok then return fallback end
	return res
end

function IN:_observe(inst, now)
	local def = inst.def
	local bb = ALB.blackboard
	return {
		bot_valid = self:_bot_valid(inst.bot),
		reserved = (not bb) or (bb:owner_of(inst.key) == inst.bot_key),
		target_exists = guarded(def.exists, false, inst.target) and true or false,
		-- Fails SAFE as "still needed": a throwing sensor must not report work as
		-- finished, which would leave a broken target looking healthy.
		target_needs = guarded(def.still_needed, true, inst.target, now) and true or false,
		can_navigate = self:_reachable(def, inst.target),
		at_position = self:_at_position(inst, now),
		began = inst.began and true or false,
		interaction_done = inst.began and
			(guarded(def.interaction_done, false, inst, now) and true or false) or false,
		elapsed = now - (inst.state_since or now),
		reach_elapsed = inst.reach_since and (now - inst.reach_since) or 0,
	}
end

-- Send the bot to the target. Tagged alb_task so the loot scheduler treats the
-- bot as committed, exactly as the coordinator's own objectives are.
function IN:_issue_move(inst, now)
	local def = inst.def
	if def.in_place then return true end
	local ok = pcall(function()
		local p = def.interaction_pos(inst.target)
		local nd = p and ALB.nav.data_from_pos(p)
		if not nd then return end
		local obj = {
			type = "free", haste = "run", pose = "crouch", path_ahead = true,
			nav_seg = nd.nav_seg, area = nd.area,
			-- Keep the requested position: the navmesh snaps every point in a
			-- polygon to one centre, and two bots working nearby targets would
			-- otherwise be sent to the same spot. v5.7: the rule lives in
			-- nav/placement.lua, shared with the behaviour manager -- this file
			-- carried a second copy of it.
			pos = ALB.placement.mesh_point(p, nd),
			interrupt_health = ALB.C.carry_interrupt_health,
			destroy_clbk_key = false,
			alb_task = inst.def.id,
		}
		inst.bot:brain():set_objective(obj)
	end)
	return ok
end

-- React to entering `next_state`. This is where the driver DOES things; the FSM
-- only decides. `now` is threaded in because state_since is not updated until
-- after the transition, and an interaction that needs the current time (an ECM
-- expiry, say) must get the real one.
function IN:_on_transition(inst, next_state, now)
	local S = FSM.STATE
	if next_state == S.NAVIGATE then
		-- The cumulative reach budget starts here and is NOT reset by later
		-- navigate/acquire oscillation -- that is the whole point of it.
		if not inst.reach_since then inst.reach_since = now end
		self:_issue_move(inst, now)
	elseif next_state == S.BEGIN then
		inst.began = guarded(inst.def.begin, false, inst.bot, inst.target, inst, now)
			and true or false
	end
end

-- v5.7: is this instance's bot being driven by somebody else?
function IN:_suspended(inst)
	local SUS = ALB.suspension
	if not (SUS and SUS.is_suspended) then return false end
	local ok, yes = pcall(function() return SUS:is_suspended(inst.bot_key) end)
	return (ok and yes) and true or false
end

-- Hold an instance still while its bot is suspended.
--
-- THE FSM IS NOT MODIFIED, and that is the point. Every phase bound in
-- interaction/fsm.lua is expressed as `now - state_since`, so sliding the two
-- timestamps forward by the elapsed time makes the instance's clocks stand still:
-- no per-phase timeout fires, the cumulative reach budget does not tick down, and
-- -- most importantly -- the reservation stays held, so nobody else is sent to a
-- target this bot is coming back to.
--
-- The alternative, failing the instance and re-acquiring later, would hand the
-- target to another bot mid-fight and lose the walk that had already been done.
function IN:_freeze(inst, dt)
	if not dt or dt <= 0 then return end
	inst.state_since = (inst.state_since or 0) + dt
	if inst.reach_since then inst.reach_since = inst.reach_since + dt end
end

function IN:_advance(inst, now)
	local obs = self:_observe(inst, now)
	local next_state, reason = FSM.step(inst.state, obs, inst.def.cfg)
	if next_state ~= inst.state then
		self:_on_transition(inst, next_state, now)
		inst.state = next_state
		inst.state_since = now
		inst.reason = reason
		-- No `if logger:on(...)` guard: the lazy `fmt, ...` form already skips
		-- formatting past the gate, and this runs once per transition rather than
		-- once per scan. Gameplay code branching on the logger is what
		-- test_log_overhead forbids outright.
		ALB.logger:debug(ALB.logger.SUB.tasks, { bot = inst.bot_key, task = inst.id },
			"%s -> %s (%s)", tostring(inst.def.id), tostring(next_state),
			tostring(reason or "-"))
	end
	return FSM.is_terminal(inst.state), reason or inst.reason
end

-- End an instance. Everything that could strand a target is undone here, and
-- this is the ONLY path out of the instance table -- so there is one place to
-- read to know cleanup is complete.
function IN:_finish(inst, reason, now)
	local bb = ALB.blackboard
	if bb and bb:owner_of(inst.key) == inst.bot_key then bb:release(inst.key) end

	-- Clear our objective so the bot rejoins the loot pool instead of standing
	-- where it was left. Only ours: never stomp a player order or vanilla combat.
	pcall(function()
		if not ALB.util.is_alive(inst.bot) then return end
		local obj = ALB.bots.current_objective(inst.bot)
		if obj and obj.alb_task == inst.def.id then inst.bot:brain():set_objective(nil) end
	end)

	if inst.state == FSM.STATE.FAILED then self:_set_cooldown(inst.key, now) end
	self:record(reason)
	self._instances[inst.key] = nil

	if ALB.events and ALB.events.emit then
		-- Same event the coordinator's lifecycle emits, so session stats keep
		-- counting this work without knowing which mechanism ran it.
		ALB.events:emit("alb_task_done",
			{ id = inst.id, type = inst.def.id, reason = reason })
	end
	ALB.logger:info(ALB.logger.SUB.tasks, { bot = inst.bot_key, task = inst.id },
		"%s %s (%s)", tostring(inst.def.id),
		inst.state == FSM.STATE.COMPLETED and "completed" or "failed", tostring(reason))
end

--============================================================================
-- assignment
--============================================================================

function IN:_next_instance_id()
	self._next_id = self._next_id + 1
	return self._next_id
end

-- Bots this manager may use. Takes the arbiter's allocation for the non-loot
-- category when it is arbitrating, exactly as the coordinator does, so the crew
-- is divided once rather than twice.
function IN:_available_bots()
	local list
	if ALB.arbiter then
		list = ALB.arbiter:pool_for("tasks")
	end
	if not list then
		local ok, got = pcall(ALB.bots.available)
		list = (ok and type(got) == "table") and got or {}
	end
	-- v5.7: re-filter for suspension here rather than trusting whatever produced
	-- the pool. `bots.available()` already excludes suspended bots, but the arbiter
	-- hands out a partition struck a phase earlier, and a bot can be suspended in
	-- between. Claiming a target for a bot somebody else is driving would freeze
	-- that target immediately and for as long as the fight lasts.
	local SUS = ALB.suspension
	if not (SUS and SUS.is_suspended) then return list end
	local out = {}
	for i = 1, #list do
		local unit = list[i]
		local ok, yes = pcall(function() return SUS:is_suspended(unit:key()) end)
		if not (ok and yes) then out[#out + 1] = unit end
	end
	return out
end

-- Is `target` available to be assigned right now?
--
-- The `still_needed` check is not redundant with the FSM's VALIDATE phase. A
-- definition's discover() may legitimately list a target that no longer needs
-- anything -- and without this the driver would claim it, walk a bot over, reach
-- VALIDATE, complete as "already_done", and then assign it again on the very
-- next scan. That is an infinite loop of pointless errands, and it is exactly
-- what the first draft of this manager did.
function IN:_assignable(def, target, key, now)
	if self._instances[key] then return false end
	if self:in_cooldown(key, now) then return false end
	local bb = ALB.blackboard
	if bb and bb:is_claimed(key) then return false end
	if not guarded(def.exists, false, target) then return false end
	-- Fails SAFE as "needed": a throwing sensor must not silently drop real work.
	if not guarded(def.still_needed, true, target, now) then return false end
	-- v5.7: do not START work in a hot spot. A bot that walks to a drill mid-
	-- firefight, crouches and holds still is a bot that dies next to a drill it
	-- never fixed. Work already under way is unaffected -- interrupting it would
	-- throw away the walk and the reservation for nothing -- and a bot suspended by
	-- a combat AI has its instance frozen rather than abandoned.
	if ALB.settings and ALB.settings.interaction_danger_pause and not def.in_place then
		local pos = guarded(def.interaction_pos, nil, target)
		if pos and ALB.danger and ALB.danger.is_hot(pos) then return false end
	end
	return true
end

function IN:_assign(ctx, now)
	local bots = self:_available_bots()
	if #bots == 0 then return 0 end
	local used, started = {}, 0
	local cap = (ALB.C and ALB.C.max_assign_per_tick) or 2

	for _, def in ipairs(self._defs) do
		if started >= cap then break end
		if def_enabled(def) then
			local targets = guarded(def.discover, nil, ctx)
			if type(targets) == "table" then
				for _, target in ipairs(targets) do
					if started >= cap then break end
					local key = target_key(target)
					if key ~= nil and self:_assignable(def, target, key, now)
						and self:_reachable(def, target) then
						local free = {}
						for _, b in ipairs(bots) do
							local okk, bk = pcall(function() return b:key() end)
							if okk and bk ~= nil and not used[bk] then free[#free + 1] = b end
						end
						local pos = (not def.in_place) and guarded(def.interaction_pos, nil, target) or nil
						local ranked = IN.eligible(free, target, def, pos)
						local bot = ranked[1]
						if bot then
							local bot_key = bot:key()
							local bb = ALB.blackboard
							-- Claim carries why and when, so the teamwork layer can
							-- tell a long job from an abandoned one.
							local claimed = (not bb) or bb:claim(key, bot_key,
								{ intent = def.id, since = now })
							if claimed then
								used[bot_key] = true
								started = started + 1
								self._instances[key] = {
									id = self:_next_instance_id(),
									def = def, target = target, key = key,
									bot = bot, bot_key = bot_key,
									state = FSM.STATE.RESERVED, state_since = now,
									began = false,
								}
							end
						end
					end
				end
			end
		end
	end
	return started
end

--============================================================================
-- manager
--============================================================================

function IN:tick(t)
	FSM = FSM or ALB.interaction_fsm
	if not FSM then return 0 end
	if not (ALB.settings and ALB.settings.interaction_fsm) then
		if next(self._instances) then self:_abandon_all("disabled", t or 0) end
		return 0
	end
	if #self._defs == 0 then return 0 end   -- inert until something registers
	local now = t or 0
	-- How long since the last pass, for the freeze below. Zero on the first tick
	-- and across a heist boundary, which is exactly right: nothing to compensate.
	local dt = now - (self._last_tick or now)
	self._last_tick = now

	-- Advance first, THEN assign, in two separate loops. Terminals are collected
	-- rather than removed mid-iteration, and a target freed this scan becomes
	-- assignable on the next -- which keeps both loops simple and safe.
	local finished = {}
	for _, inst in pairs(self._instances) do
		if self:_suspended(inst) then
			self:_freeze(inst, dt)
		else
			local ok, terminal, reason = pcall(function() return self:_advance(inst, now) end)
			if not ok then
				finished[#finished + 1] = { inst = inst, reason = "advance_error" }
			elseif terminal then
				finished[#finished + 1] = { inst = inst, reason = reason }
			end
		end
	end
	for _, entry in ipairs(finished) do
		self:_finish(entry.inst, entry.reason, now)
	end

	local ctx = { t = now, loud = false }
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if snap then ctx.loud, ctx.world = snap.loud, snap end
	return self:_assign(ctx, now) or 0
end

function IN:_abandon_all(reason, now)
	local all = {}
	for _, inst in pairs(self._instances) do all[#all + 1] = inst end
	for _, inst in ipairs(all) do
		inst.state = FSM.STATE.FAILED
		self:_finish(inst, reason, now)
	end
end

--== diagnostics =============================================================

-- One row per live instance, for the debug dump. Everything here is a string or
-- a number: a dump that crashes on a userdata is a dump nobody gets to read.
function IN:status(now)
	local out = {}
	for key, inst in pairs(self._instances) do
		out[#out + 1] = {
			id = inst.id,
			definition = inst.def.id,
			target = tostring(key),
			owner = tostring(inst.bot_key),
			state = inst.state,
			reason = inst.reason,
			age = (now or 0) - (inst.state_since or 0),
		}
	end
	table.sort(out, function(a, b) return a.id < b.id end)
	return out
end

-- How many targets could be worked on right now, across every enabled
-- definition. Read by the goal arbiter as part of the non-loot workload, so the
-- crew is divided once over ALL such work rather than once per mechanism.
function IN:discoverable(ctx)
	if not (ALB.settings and ALB.settings.interaction_fsm) then return 0 end
	local now = (ctx and ctx.t) or 0
	local n = 0
	for _, def in ipairs(self._defs) do
		if def_enabled(def) then
			local targets = guarded(def.discover, nil, ctx)
			if type(targets) == "table" then
				for _, target in ipairs(targets) do
					local key = target_key(target)
					if key ~= nil and self:_assignable(def, target, key, now) then n = n + 1 end
				end
			end
		end
	end
	return n
end

function IN:active_count()
	local n = 0
	for _ in pairs(self._instances) do n = n + 1 end
	return n
end

function IN:_clear()
	self._instances = {}
	self._cooldown = {}
	self._telemetry = {}
	self._last_tick = nil
end

-- v5.7: what a bot is in the middle of, for the suspension layer. A bot can own
-- at most one instance at a time (the assignment loop marks a bot used the moment
-- it takes one), so the first match is the only match.
function IN:resume_point_for(bot_key)
	for key, inst in pairs(self._instances) do
		if inst.bot_key == bot_key then
			return {
				kind = "interaction",
				instance_id = inst.id,
				definition = tostring(inst.def.id),
				target_key = tostring(key),
				state = tostring(inst.state),
			}
		end
	end
	return nil
end

if ALB.suspension and ALB.suspension.register_source then
	ALB.suspension:register_source("interaction", function(bot_key)
		return ALB.interaction:resume_point_for(bot_key)
	end)
end

function IN:on_start() self:_clear() end
function IN:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(IN)
end

return IN
