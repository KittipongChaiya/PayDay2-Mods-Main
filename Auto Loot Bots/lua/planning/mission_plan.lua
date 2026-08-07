-- Auto Loot Bots :: mission planner (v5 planning)
--
-- Reads the world model's snapshot and decomposes one goal -- "run this heist" --
-- into an ordered list of concrete steps: revive, fix_drill, defend,
-- collect_loot, deliver_loot, stage_loot, go_escape.
--
-- IT ISSUES NOTHING. This manager publishes a plan and stops. No bot is touched,
-- no objective set, no task started; whether anything acts on the plan is the
-- arbitration layer's decision in V5.3. That separation is deliberate and is
-- asserted by a test: a planner that quietly started giving orders would be a
-- behaviour change smuggled into a read-only phase, and the whole v5 cadence
-- depends on read-only phases actually being read-only.
--
-- WHY A DECOMPOSITION RATHER THAN RULES. The interesting decisions are nested and
-- conditional, and the most valuable one is anticipatory: with bags on the floor
-- and nowhere to secure them yet, the plan is collect-then-STAGE rather than
-- collect-then-deliver -- move the loot forward now so the run does not start
-- from cold the moment an escape appears. Written as flat rules, every rule
-- re-derives the same conditions; written as a decomposition, each level states
-- exactly one decision.
--
-- NO MAP KNOWLEDGE. The domain below reasons only over counts and flags that the
-- world model already publishes generically (loose bags, drop-offs, escape
-- availability, downed crew, threat level, jammed drills). Nothing here knows
-- what heist it is on, which is what keeps it working across vanilla and DLC
-- maps alike.
--
-- THE DOMAIN IS PUBLIC DATA. `mission_plan.DOMAIN` can be read for diagnostics or
-- replaced wholesale by a future module; the decomposer treats any task it does
-- not define as a primitive step, so a contributed step needs no registration.

local ALB = _G.AutoLootBots

ALB.mission_plan = ALB.mission_plan or (ALB.Manager and ALB.Manager.new("mission_plan"))
	or { name = "mission_plan", enabled = true }
local MP = ALB.mission_plan

MP._steps = MP._steps or {}
MP._state = MP._state or {}
MP._last_names = MP._last_names or nil

MP.GOAL = "run_heist"

--============================================================================
-- the domain
--============================================================================
-- Method order within a task IS the priority order: the first applicable method
-- wins, so the more urgent case is listed first. A task with no applicable method
-- contributes nothing, which is how "there is nothing to do about this" is
-- expressed -- see planning/htn.lua.

MP.DOMAIN = {
	-- The four standing concerns, always in this order. Casualties first (a
	-- downed teammate is the most expensive thing to ignore), then mission
	-- objectives, then holding ground, then loot, then leaving.
	-- v5.7: `hold_ground` is gone. It decomposed to a `defend` step, which is combat
	-- planning -- and combat planning is not this mod's to do. It also had no
	-- consumer: nothing ever read the step, so removing it changes no behaviour,
	-- only the honesty of the plan. A combat AI that wants to know the crew is
	-- under pressure reads ALB.api.danger(), which is a better answer than a step
	-- nobody executes.
	run_heist = { methods = { {
		name = "standing_concerns",
		subtasks = { "secure_crew", "secure_objectives", "handle_loot", "leave" },
	} } },

	secure_crew = { methods = {
		{ name = "revive", when = function(s) return s.downed > 0 end, subtasks = { "revive" } },
	} },

	secure_objectives = { methods = {
		{ name = "drills", when = function(s) return s.drills_pending > 0 end,
			subtasks = { "fix_drill" } },
	} },

	handle_loot = { methods = {
		-- No bags, nothing to plan. Listed first so the common calm case exits
		-- immediately rather than falling through two conditions.
		{ name = "none", when = function(s) return s.loose <= 0 end, subtasks = {} },
		{ name = "deliver", when = function(s) return s.dests > 0 end,
			subtasks = { "collect_loot", "deliver_loot" } },
		-- Bags but nowhere to put them: stage forward now. This is the whole
		-- reason the planner exists rather than reacting scan by scan.
		{ name = "stage_forward", subtasks = { "collect_loot", "stage_loot" } },
	} },

	leave = { methods = {
		{ name = "go", when = function(s)
			return s.escape_available and s.loose <= 0 and s.downed <= 0
		end, subtasks = { "go_escape" } },
	} },
}

--============================================================================
-- state construction (pure)
--============================================================================

-- Reduce the world snapshot (plus a few guarded extras the snapshot does not
-- carry) to the flat facts the domain's conditions test. Every field has a
-- default, so a partial snapshot yields a valid -- if empty -- plan.
function MP.build_state(snap, extras)
	snap = snap or {}
	extras = extras or {}
	local team = snap.team or {}
	local loot = snap.loot or {}
	local threat = snap.threat or {}
	local escape = snap.escape or {}
	return {
		loose = loot.loose or 0,
		dests = snap.dests or 0,
		escape_available = escape.available and true or false,
		downed = team.downed_count or #(team.downed or {}),
		bots = team.bot_count or 0,
		threat = threat.level or "safe",
		loud = snap.loud and true or false,
		drills_pending = extras.drills_pending or 0,
	}
end

--============================================================================
-- manager
--============================================================================

-- Facts the world model does not carry, read defensively. A sensor that throws
-- costs its own step, never the plan: `drills_pending` simply stays 0, and the
-- rest of the mission is still planned.
function MP:_extras()
	local out = { drills_pending = 0 }
	local DR = ALB.drills
	if DR and type(DR.list) == "function" then
		local ok, list = pcall(function() return DR:list() end)
		if ok and type(list) == "table" then
			local n = 0
			for i = 1, #list do
				if DR.needs_attention and DR.needs_attention(list[i].state) then n = n + 1 end
			end
			out.drills_pending = n
		end
	end
	return out
end

function MP:_clear()
	self._steps = {}
	self._state = {}
	self._last_names = nil
	if ALB.blackboard then ALB.blackboard:clear("mission_plan") end
end

function MP:tick(t)
	if not (ALB.settings and ALB.settings.mission_planning) then
		if self._last_names ~= nil or #self._steps > 0 then self:_clear() end
		return
	end
	local snap = ALB.world_model and ALB.world_model:snapshot()
	if not (snap and snap.in_heist) then
		if #self._steps > 0 then self:_clear() end
		return
	end

	local state = MP.build_state(snap, self:_extras())
	local steps = ALB.htn.decompose(MP.GOAL, state, MP.DOMAIN)
	self._steps, self._state = steps, state

	if ALB.blackboard then
		ALB.blackboard:set("mission_plan",
			{ goal = MP.GOAL, steps = steps, state = state, t = t or 0 })
	end

	-- Log the plan only when it CHANGES. A plan line every scan would bury the
	-- one thing worth seeing, which is the moment the crew's intent shifts.
	local names = ALB.htn.names(steps)
	if names ~= self._last_names then
		self._last_names = names
		ALB.logger:info(ALB.logger.SUB.behavior, nil, "plan: %s",
			names ~= "" and names or "(nothing to do)")
	end
end

--== queries =================================================================

function MP:steps() return self._steps end
function MP:state() return self._state end
function MP:has_step(name) return ALB.htn.contains(self._steps, name) end
function MP:step(name) return ALB.htn.find(self._steps, name) end

-- The current plan as one readable line, for the diagnostics dump.
function MP:describe() return ALB.htn.names(self._steps) end

function MP:on_start() self:_clear() end
function MP:on_stop() self:_clear() end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(MP)
end

return MP
