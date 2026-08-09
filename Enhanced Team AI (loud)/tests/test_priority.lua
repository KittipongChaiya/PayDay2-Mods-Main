-- tactics/priority.lua -- the S1 adapter: TeamAILogicIdle._get_priority_attention.
--
-- This wrapper runs several times a second for every bot, from four different
-- logic states. Its contract with the engine has to be exact, and its cost has
-- to be a table lookup.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(open)
	mock.install_engine({
		groupai = { whisper_mode = not open, enemy_weapons_hot = open and true or false },
	})
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("core/profiles.lua")
	ns.budget = mock.load("core/budget.lua")
	ns.blackboard = mock.load("core/blackboard.lua")
	ns.gate = mock.load("gate.lua")
	ns.patch = mock.load("patch/apply.lua")
	mock.load("world/geometry.lua")
	local P = mock.load("tactics/priority.lua")
	ns.gate:evaluate(0)
	return P, ns
end

-- Install just this adapter and return the engine-visible function.
local function install(ns)
	ns.patch:install()
	return _G.TeamAILogicIdle._get_priority_attention
end

local function scene(o)
	o = o or {}
	local vanilla_pick = o.vanilla_pick
	local objects = {}
	for _, att in ipairs(o.objects or {}) do objects[att.u_key] = att end
	local unit = mock.unit({ name = o.bot or "bot1" })
	local data = mock.logic_data({ unit = unit, vanilla_pick = vanilla_pick, t = o.t or 0 })
	return data, objects, unit
end

T.test("with the gate shut the vanilla answer is returned untouched", function()
	local P, ns = fresh(false)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 4 })
	local data, objects = scene({ vanilla_pick = pick, objects = { pick } })
	local a, b, c = fn(data, objects)
	T.eq(a, pick)
	T.eq(b, 4)
	T.eq(c, pick.reaction)
end)

T.test("with no advice the vanilla answer is returned untouched", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 4 })
	local data, objects = scene({ vanilla_pick = pick, objects = { pick } })
	local a, b = fn(data, objects)
	T.eq(a, pick, "no plan means behave exactly like vanilla")
	T.eq(b, 4)
end)

T.test("advice redirects the bot onto the planned target", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local near_cop = mock.attention({ name = "cop1", mock_slot = 4 })
	local dozer = mock.attention({ name = "dozer", dis = 1500 })
	local data, objects, unit = scene({ vanilla_pick = near_cop, objects = { near_cop, dozer }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = dozer.u_key }, 1, 5)
	local a = fn(data, objects)
	T.eq(a, dozer, "the crew decided the Bulldozer matters more than the nearest patrolman")
end)

T.test("the wrapper always returns exactly three values", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = pick.u_key }, 1, 5)
	T.eq(select("#", fn(data, objects)), 3, "the engine unpacks three; anything else is a bug")
end)

T.test("the four-argument call site is forwarded correctly", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	-- TeamAILogicDisabled passes a fourth argument. Dropping it would change
	-- vanilla's behaviour for a downed bot.
	local pick = mock.attention({ name = "cop1" })
	local data, objects = scene({ vanilla_pick = pick, objects = { pick } })
	mock.clear_calls()
	fn(data, objects, nil, true)
	local call = mock.called("TeamAILogicIdle._get_priority_attention")
	T.eq(call.n, 4, "all four arguments reach the original")
	T.eq(call.args[4], true)
end)

T.test("a target the engine did not offer is never returned", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick }, t = 1 })
	-- The plan is one tick out of date and names a cop this bot no longer sees.
	ns.blackboard:set_advice(unit:key(), { focus_key = mock.opaque_key("ghost") }, 1, 5)
	T.eq(fn(data, objects), pick, "handing the engine an attention object it has no record of is a crash")
end)

T.test("an unidentified target is never chosen", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local ghost = mock.attention({ name = "ghost", identified = false })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, ghost }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = ghost.u_key }, 1, 5)
	T.eq(fn(data, objects), pick)
end)

T.test("a non-hostile target is never chosen", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local civ = mock.attention({ name = "civ", reaction = _G.AIAttentionObject.REACT_IDLE })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, civ }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = civ.u_key }, 1, 5)
	T.eq(fn(data, objects), pick, "the mod must never point a bot at a civilian")
end)

T.test("the reaction returned is the engine's own, never raised", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local other = mock.attention({ name = "cop2", reaction = _G.AIAttentionObject.REACT_AIM })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	local _, _, reaction = fn(data, objects)
	T.eq(reaction, _G.AIAttentionObject.REACT_AIM, "we choose targets, we do not upgrade aggression")
end)

T.test("expired advice is ignored", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local other = mock.attention({ name = "cop2" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 100 })
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	T.eq(fn(data, objects), pick, "a plan from ninety seconds ago is not a plan")
end)

T.test("switching targeting off returns the vanilla answer", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	ns.config:set("targeting", false)
	local pick = mock.attention({ name = "cop1" })
	local other = mock.attention({ name = "cop2" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	T.eq(fn(data, objects), pick)
end)

T.test("the priority slot stays inside the engine's own vocabulary", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 5 })
	local other = mock.attention({ name = "cop2" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	local _, slot = fn(data, objects)
	T.truthy(slot >= 1 and slot <= 7, "callers branch on this number; inventing a new range breaks them")
end)

T.test("an unseen chosen target gets a slot in the not-visible band", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 5 })
	local unseen = mock.attention({ name = "cop2", verified = false })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, unseen }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = unseen.u_key }, 1, 5)
	local _, slot = fn(data, objects)
	T.truthy(slot > 3, "the engine uses slot > 3 to mean 'not something I can act on right now'")
end)

T.test("a bot with no unit is handled without raising", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local data = mock.logic_data({ vanilla_pick = pick })
	data.unit = nil
	local ok, a = pcall(fn, data, {})
	T.truthy(ok)
	T.eq(a, pick)
end)

T.test("the vanilla answer is kept when it is already the planned target", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 2 })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = pick.u_key }, 1, 5)
	local a, slot = fn(data, objects)
	T.eq(a, pick)
	T.eq(slot, 2, "agreeing with the engine means changing nothing at all, including the slot")
end)

T.test("a cool bot gets the reaction the engine would have clamped it to", function()
	-- teamailogicbase.lua:103 clamps a cool bot to REACT_SURPRISED. Returning the
	-- contact's raw REACT_COMBAT would force a combat logic state the engine had
	-- deliberately kept the bot out of.
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local other = mock.attention({ name = "cop2" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 1 })
	data.cool = true
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	local chosen, _, reaction = fn(data, objects)
	if chosen == other then
		T.eq(reaction, _G.AIAttentionObject.REACT_SURPRISED, "the cool clamp was skipped")
	end
end)

T.test("an immobilised bot gets the stationary clamp", function()
	-- coplogicattack.lua:1501 -- a bot held in place by its objective is clamped
	-- to REACT_SHOOT.
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local other = mock.attention({ name = "cop2" })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, other }, t = 1 })
	data.objective = { pos = _G.Vector3(0, 0, 0), in_place = true }
	ns.blackboard:set_advice(unit:key(), { focus_key = other.u_key }, 1, 5)
	local _, _, reaction = fn(data, objects)
	T.truthy(reaction <= _G.AIAttentionObject.REACT_SHOOT, "the stationary clamp was skipped")
end)

T.test("a low-reaction target lands in vanilla's promoted slot band", function()
	-- teamailogicidle.lua:1058 pushes anything below REACT_COMBAT into 11-22.
	-- Returning 2 for such a target flips the `slot > 3` branches in
	-- TeamAILogicAssault at :171 and :183.
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1", mock_slot = 5 })
	local timid = mock.attention({ name = "cop2", reaction = _G.AIAttentionObject.REACT_AIM })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, timid }, t = 1 })
	ns.blackboard:set_advice(unit:key(), { focus_key = timid.u_key }, 1, 5)
	local chosen, slot = fn(data, objects)
	T.eq(chosen, timid)
	T.truthy(slot > 10, "a REACT_AIM contact belongs in the promoted band, got " .. tostring(slot))
end)

T.test("a target the engine would not engage at all is declined", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local timid = mock.attention({ name = "cop2", reaction = _G.AIAttentionObject.REACT_AIM })
	local data, objects, unit = scene({ vanilla_pick = pick, objects = { pick, timid }, t = 1 })
	data.cool = true -- clamps everything to REACT_SURPRISED, below REACT_SCARED
	ns.blackboard:set_advice(unit:key(), { focus_key = timid.u_key }, 1, 5)
	T.eq(fn(data, objects), pick, "we do not drag a bot onto something it would not fight")
end)

T.test("the wrapper forwards reaction_func to the original", function()
	local P, ns = fresh(true)
	local fn = install(ns)
	local pick = mock.attention({ name = "cop1" })
	local data, objects = scene({ vanilla_pick = pick, objects = { pick } })
	local marker = function(_, attention) return attention.reaction end
	mock.clear_calls()
	fn(data, objects, marker)
	T.eq(mock.called("TeamAILogicIdle._get_priority_attention").args[3], marker,
		"CopLogicFlee and CopLogicSniper pass their own reaction_func; dropping it changes vanilla")
end)
