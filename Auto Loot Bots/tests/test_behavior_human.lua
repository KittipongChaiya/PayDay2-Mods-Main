-- Auto Loot Bots :: humanisation inside the behaviour manager (v5)
--
-- The gate and the personas are useless until something routes through them.
-- The behaviour manager is that something: it is where a bot's tactical role is
-- chosen and acted on every scan, and therefore where v4 looks most like
-- machinery -- an entire crew pivoting on the same frame.
--
-- The first test is the one that matters for shipping: with `human_behavior`
-- off, every path below must behave exactly as it did in 4.1.0.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local acted

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/manager.lua")
	mock.load("core/registry.lua")
	mock.load("core/rng.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")        -- ALB.util.try, used by the act/reposition paths
	mock.load("human/persona.lua")
	mock.load("human/gate.lua")
	-- v5.7: _reposition snaps through the shared placement rule.
	mock.load("nav/placement.lua")
	mock.load("managers/behavior.lua")
	local ALB = _G.AutoLootBots
	ALB.rng:seed(99)
	acted = {}
	return ALB
end

local function bot(name)
	local key = mock.opaque_key(name)
	return {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(0, 0, 0) end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function() end,
			objective = function() return nil end,
		} end,
	}
end

-- A tactical behaviour that records every time it actually runs.
local function role(id, utility)
	return {
		id = id, setting = "behavior_" .. id,
		utility = function() return utility end,
		act = function(b) acted[#acted + 1] = id; return true end,
	}
end

local function register(ALB, ...)
	for _, desc in ipairs({ ... }) do
		ALB.behavior:register_behavior(desc)
		ALB.DEFAULTS[desc.setting] = false
		ALB.settings[desc.setting] = true
	end
end

local function fix_persona(ALB, key, fields)
	ALB.persona._intensity = ALB.persona._intensity_now()
	ALB.persona._cache[key] = {
		reaction = fields.reaction or 0, period = fields.period or 0,
		jitter = fields.jitter or 0, hesitation = fields.hesitation or 0,
		confirm = fields.confirm or 0, phase = fields.phase or 0,
	}
end

--== the off switch ==========================================================

T.test("with humanisation off a behaviour is acted on immediately, as in v4", function()
	local ALB = load()
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	ALB.behavior:_drive(b, { now = 0 })
	T.eq(#acted, 1, "no delay, no stagger -- exactly the v4 path")
	T.eq(acted[1], "hold_cover")
end)

T.test("with humanisation off a bot re-evaluates every single scan", function()
	local ALB = load()
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	for i = 1, 5 do ALB.behavior:_drive(b, { now = i * 0.01 }) end
	T.eq(#acted, 5)
end)

--== reaction ================================================================

T.test("a humanised bot does not act on the scan it decides", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0.3 })
	ALB.behavior:_drive(b, { now = 0 })
	T.eq(#acted, 0, "the intention has to settle first")
end)

T.test("it acts once its reaction time has passed", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0.3 })
	ALB.behavior:_drive(b, { now = 0 })
	ALB.behavior:_drive(b, { now = 0.2 })
	T.eq(#acted, 0)
	ALB.behavior:_drive(b, { now = 0.4 })
	T.eq(#acted, 1)
end)

T.test("a deliberating bot keeps its previous objective rather than being released", function()
	-- Releasing mid-deliberation would have the bot stop what it was doing and
	-- stand still for the reaction window: worse than either option.
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40), role("regroup", 10))
	local b = bot("A")
	local released = false
	fix_persona(ALB, b:key(), { reaction = 0.3 })

	ALB.behavior:_drive(b, { now = 0 })
	ALB.behavior:_drive(b, { now = 0.4 })          -- commits to hold_cover
	T.eq(#acted, 1)
	ALB.behavior._release = function() released = true end
	ALB.settings.behavior_hold_cover = false        -- now regroup is the best option
	ALB.behavior:_drive(b, { now = 0.5 })           -- ...but is still settling
	T.falsy(released, "the bot must not be cut loose while it makes up its mind")
end)

--== staggered re-evaluation =================================================

T.test("a bot that is not due does not re-select at all", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0, period = 1.0, phase = 0 })

	ALB.behavior:_drive(b, { now = 0 })       -- first look: allowed, acts at once
	T.eq(#acted, 1)
	ALB.behavior:_drive(b, { now = 0.3 })     -- not due
	ALB.behavior:_drive(b, { now = 0.6 })     -- not due
	T.eq(#acted, 1, "a bot that is not reconsidering must not re-issue")
	ALB.behavior:_drive(b, { now = 1.1 })
	T.eq(#acted, 2)
end)

T.test("two bots with the same period do not act on the same scan", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local a, b = bot("A"), bot("B")
	fix_persona(ALB, a:key(), { reaction = 0, period = 1.0, phase = 0.0 })
	fix_persona(ALB, b:key(), { reaction = 0, period = 1.0, phase = 0.5 })
	ALB.behavior:_drive(a, { now = 0 })
	ALB.behavior:_drive(b, { now = 0 })
	acted = {}
	ALB.behavior:_drive(a, { now = 1.1 })
	ALB.behavior:_drive(b, { now = 1.1 })
	T.eq(#acted, 1, "the crew must not move as one organism")
end)

--== hesitation ==============================================================

T.test("a marginal winner is not switched to", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40), role("regroup", 39))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0, hesitation = 0.2 })
	ALB.behavior:_drive(b, { now = 0 })
	T.eq(#acted, 0, "40 against 39 is a coin toss, not a decision")
end)

T.test("a clear winner is acted on without hesitation", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40), role("regroup", 5))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0, hesitation = 0.2 })
	ALB.behavior:_drive(b, { now = 0 })
	T.eq(#acted, 1)
end)

T.test("a sole candidate has nothing to hesitate against", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0, hesitation = 0.5 })
	ALB.behavior:_drive(b, { now = 0 })
	T.eq(#acted, 1)
end)

--== select's runner-up ======================================================

T.test("select reports the runner-up alongside the winner", function()
	local ALB = load()
	local BH = ALB.behavior
	local list = {
		{ id = "a", utility = function() return 10 end },
		{ id = "b", utility = function() return 40 end },
		{ id = "c", utility = function() return 25 end },
	}
	local chosen, runner_up = BH.select(list, nil, {}, nil, {})
	T.eq(chosen.id, "b")
	T.eq(runner_up, 25)
end)

T.test("select reports no runner-up when only one behaviour is viable", function()
	local ALB = load()
	local chosen, runner_up = ALB.behavior.select(
		{ { id = "a", utility = function() return 10 end } }, nil, {}, nil, {})
	T.eq(chosen.id, "a")
	T.eq(runner_up, nil)
end)

T.test("the runner-up is the raw utility, unaffected by hysteresis", function()
	-- Hesitation asks "were these genuinely close", which is a question about the
	-- options themselves, not about which one we happened to be running.
	local ALB = load()
	local list = {
		{ id = "stay", utility = function() return 30 end },
		{ id = "switch", utility = function() return 32 end },
	}
	local chosen, runner_up = ALB.behavior.select(list, nil, {}, { id = "stay" },
		{ hysteresis = 1.25 })
	T.eq(chosen.id, "stay", "hysteresis still decides the winner")
	T.eq(runner_up, 32, "but the runner-up is reported at face value")
end)

--== movement variation ======================================================

T.test("a humanised reposition is offset from the exact point", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	local seen
	ALB.nav = { data_from_pos = function(pos)
		seen = pos
		return { nav_seg = 1, area = {}, pos = pos }
	end }
	local b = bot("A")
	fix_persona(ALB, b:key(), { jitter = 120 })
	ALB.behavior:_reposition(b, _G.Vector3(1000, 1000, 50))
	T.truthy(seen, "nav was asked for a position")
	T.falsy(seen.x == 1000 and seen.y == 1000, "the destination must be loosened")
	T.eq(seen.z, 50, "but never vertically")
end)

T.test("an offset that misses the navmesh falls back to the exact position", function()
	-- A jittered point can land off-mesh. Giving up would mean humanisation
	-- silently stops bots repositioning at all.
	local ALB = load()
	ALB.settings.human_behavior = true
	local asked = {}
	ALB.nav = { data_from_pos = function(pos)
		asked[#asked + 1] = pos
		if #asked == 1 then return nil end            -- the jittered point is off-mesh
		return { nav_seg = 1, area = {}, pos = pos }
	end }
	local b = bot("A")
	fix_persona(ALB, b:key(), { jitter = 120 })
	T.truthy(ALB.behavior:_reposition(b, _G.Vector3(1000, 1000, 50)))
	T.eq(#asked, 2, "it must retry with the exact point")
	T.eq(asked[2].x, 1000)
	T.eq(asked[2].y, 1000)
end)

T.test("with humanisation off the exact position is used and tried once", function()
	local ALB = load()
	local asked = {}
	ALB.nav = { data_from_pos = function(pos)
		asked[#asked + 1] = pos
		return { nav_seg = 1, area = {}, pos = pos }
	end }
	ALB.behavior:_reposition(bot("A"), _G.Vector3(1000, 1000, 50))
	T.eq(#asked, 1)
	T.eq(asked[1].x, 1000)
	T.eq(asked[1].y, 1000)
end)

T.test("a genuinely unreachable destination still fails, rather than looping", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	local asked = 0
	ALB.nav = { data_from_pos = function() asked = asked + 1; return nil end }
	local b = bot("A")
	fix_persona(ALB, b:key(), { jitter = 120 })
	T.falsy(ALB.behavior:_reposition(b, _G.Vector3(1000, 1000, 50)))
	T.eq(asked, 2, "one jittered attempt, one exact -- and then it gives up")
end)

--== lifecycle ===============================================================

T.test("stopping the manager clears the gate and persona state", function()
	local ALB = load()
	ALB.settings.human_behavior = true
	register(ALB, role("hold_cover", 40))
	local b = bot("A")
	fix_persona(ALB, b:key(), { reaction = 0.3 })
	ALB.behavior:_drive(b, { now = 0 })
	T.truthy(ALB.human_gate:pending(b:key()))
	ALB.behavior:on_stop()
	T.eq(ALB.human_gate:pending(b:key()), nil)
	T.eq(ALB.persona:count(), 0)
end)

--============================================================================
-- the stutter: re-issuing the same objective every scan
--============================================================================
-- Reported in-game with hold_cover on: bots walk in start-stop bursts, fire in
-- broken bursts, and cluster/scatter in a loop.
--
-- The dominant cause is here. _drive calls the chosen behaviour's act() on EVERY
-- scan while that behaviour keeps winning, and act() calls _reposition, which
-- calls brain:set_objective. The objective carries action_duration 2.0 but is
-- replaced every 0.4s, so the bot's current action is cancelled and restarted
-- four or five times before it could ever complete -- which is exactly what
-- stuttering movement and interrupted firing look like.
--
-- The fix is to stop re-issuing an objective the bot is already carrying out.

local function repositioning_bot(name, x)
	local b = bot(name)
	local issued = {}
	local objective = nil
	b.position = function() return _G.Vector3(x or 0, 0, 0) end
	b.brain = function() return {
		is_available_for_assignment = function() return true end,
		set_objective = function(_, obj) issued[#issued + 1] = obj; objective = obj end,
		objective = function() return objective end,
	} end
	b._issued = issued
	b._clear_objective = function() objective = nil end
	return b
end

local function nav_ok(ALB)
	ALB.nav = { data_from_pos = function(pos)
		return { nav_seg = 1, area = {}, pos = pos }
	end }
	ALB.bots = ALB.bots or {}
	ALB.bots.current_objective = function(u)
		local ok, o = pcall(function() return u:brain():objective() end)
		return ok and o or nil
	end
end

T.test("an unchanged destination is not re-issued every scan", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	local target = _G.Vector3(5000, 0, 0)
	ALB.behavior._now = 0
	T.truthy(ALB.behavior:_reposition(b, target))
	T.eq(#b._issued, 1)
	for i = 1, 6 do
		ALB.behavior._now = i * 0.4
		ALB.behavior:_reposition(b, target)
	end
	T.eq(#b._issued, 1, "the bot was already going there; re-ordering it cancels its action")
end)

T.test("a destination that barely moves is not re-issued either", function()
	-- The cover point drifts a little every scan as the crew shuffles. Chasing
	-- that drift is what produced the start-stop walk.
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	ALB.behavior._now = 0.4
	ALB.behavior:_reposition(b, _G.Vector3(5100, 80, 0))
	T.eq(#b._issued, 1)
end)

T.test("a genuinely different destination IS issued", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	ALB.behavior._now = 0.4
	ALB.behavior:_reposition(b, _G.Vector3(-6000, 0, 0))
	T.eq(#b._issued, 2, "a real change of plan must still reach the bot")
end)

T.test("the destination is re-issued once the hold expires", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	ALB.behavior._now = 10
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	T.eq(#b._issued, 2, "a long-stale order should be refreshed, not held forever")
end)

T.test("losing our objective re-issues immediately, without waiting out the hold", function()
	-- Combat or a player order can revoke it. The guard must not leave the bot
	-- believing it is still on its way somewhere.
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	b._clear_objective()
	ALB.behavior._now = 0.4
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	T.eq(#b._issued, 2)
end)

T.test("a bot already standing at its destination is not ordered anywhere", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	T.truthy(ALB.behavior:_reposition(b, _G.Vector3(100, 0, 0)),
		"being there already counts as success")
	T.eq(#b._issued, 0, "ordering a bot to where it stands interrupts it for nothing")
end)

T.test("combat repositioning runs rather than walks", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0), { haste = "run" })
	T.eq(b._issued[1].haste, "run")
end)

T.test("the default haste is unchanged for the v3 roles", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	T.eq(b._issued[1].haste, "walk", "assist/escort/clear_path must behave as before")
end)

T.test("releasing a bot forgets its issued destination", function()
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	ALB.behavior:_release(b, b:key())
	ALB.behavior._now = 0.4
	ALB.behavior:_reposition(b, _G.Vector3(5000, 0, 0))
	T.eq(#b._issued, 2, "a released bot starts fresh")
end)

T.test("the stored destination is a Vector3 copy, not the caller's vector", function()
	-- It is compared with mvector3.distance next scan, which access-violates on a
	-- plain table, and aliasing the caller's vector would let it mutate underneath.
	local ALB = load()
	nav_ok(ALB)
	local b = repositioning_bot("A", 0)
	local target = _G.Vector3(5000, 0, 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, target)
	local stored = ALB.behavior._issued[b:key()].pos
	T.truthy(mock.is_vec3(stored))
	T.falsy(stored == target, "must be a copy")
end)

--============================================================================
-- navmesh centre snapping discards the offset
--============================================================================
-- create_nav_tracker(...):field_position() returns a point ON the mesh, and two
-- requests inside the same polygon come back as the SAME point. nav.data_from_pos
-- returns that as `pos`, and _reposition was sending it straight to the bot -- so
-- every lateral offset computed upstream was silently thrown away at the last
-- step and the crew stacked anyway. Overlapping bots then block each other's line
-- of fire, which is why the rear bot appears to stop shooting.
--
-- The lookup is still what decides reachability (nav_seg and area come from it),
-- and the floor height comes from it too -- a horizontal offset is recoverable,
-- a vertical one puts a bot in the floor. Only x and y are kept.

local function snapping_nav(ALB, centre)
	-- Every position in the polygon snaps to one centre, as the engine does.
	ALB.nav = { data_from_pos = function(_pos)
		return { nav_seg = 7, area = { id = "a" }, pos = centre }
	end }
end

T.test("the requested lateral position survives navmesh snapping", function()
	local ALB = load()
	nav_ok(ALB)
	snapping_nav(ALB, _G.Vector3(1000, 1000, 40))
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(1300, 1000, 55))
	local sent = b._issued[1].pos
	T.eq(sent.x, 1300, "the offset must reach the bot, not the polygon centre")
	T.eq(sent.y, 1000)
end)

T.test("the floor height is taken from the navmesh, not the request", function()
	local ALB = load()
	nav_ok(ALB)
	snapping_nav(ALB, _G.Vector3(1000, 1000, 40))
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(1300, 1000, 999))
	T.eq(b._issued[1].pos.z, 40, "a wrong height puts the bot inside the floor")
end)

T.test("nav_seg and area still come from the lookup", function()
	local ALB = load()
	nav_ok(ALB)
	snapping_nav(ALB, _G.Vector3(1000, 1000, 40))
	local b = repositioning_bot("A", 0)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(b, _G.Vector3(1300, 1000, 55))
	T.eq(b._issued[1].nav_seg, 7, "reachability is still the navmesh's call")
	T.eq(b._issued[1].area.id, "a")
end)

T.test("two bots in one polygon are sent to two different points", function()
	-- The whole point: same polygon, same snapped centre, different destinations.
	local ALB = load()
	nav_ok(ALB)
	snapping_nav(ALB, _G.Vector3(1000, 1000, 40))
	local a, b = repositioning_bot("A", 0), repositioning_bot("B", 50)
	ALB.behavior._now = 0
	ALB.behavior:_reposition(a, _G.Vector3(1300, 1000, 40))
	ALB.behavior:_reposition(b, _G.Vector3(700, 1000, 40))
	T.truthy(mvector3.distance(a._issued[1].pos, b._issued[1].pos) > 500,
		"overlapping bots block each other's line of fire")
end)

T.test("an unreachable offset still falls back to the exact position", function()
	-- If the offset itself does not resolve, we must not keep its coordinates --
	-- that would send the bot off the mesh.
	local ALB = load()
	nav_ok(ALB)
	local asked = {}
	ALB.nav = { data_from_pos = function(pos)
		asked[#asked + 1] = pos
		if #asked == 1 then return nil end
		return { nav_seg = 7, area = {}, pos = _G.Vector3(1000, 1000, 40) }
	end }
	ALB.settings.human_behavior = true
	local b = repositioning_bot("A", 0)
	fix_persona(ALB, b:key(), { jitter = 400 })
	ALB.behavior._now = 0
	T.truthy(ALB.behavior:_reposition(b, _G.Vector3(1000, 1000, 40)))
	T.eq(b._issued[1].pos.x, 1000, "the fallback keeps the reachable point")
	T.eq(b._issued[1].pos.y, 1000)
end)
