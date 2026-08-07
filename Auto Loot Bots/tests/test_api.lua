-- Auto Loot Bots :: unit tests for the public API (v5.7)
--
-- This is the surface another mod compiles against, so the things worth defending
-- are contract properties rather than behaviour:
--
--   * shapes are stable and always fully formed, even when the subsystem behind
--     them is absent -- a provider must never have to nil-check its way through
--     an answer;
--   * answers are FRESH tables, so a caller cannot mutate Auto Loot Bots' state
--     by writing to something it was handed;
--   * no raw engine key ever escapes -- they are userdata, they cannot be sorted
--     or printed, and they are our internal index;
--   * nothing in the read half changes anything.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua")
	mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("intel/danger.lua")
	mock.load("api/state.lua")
	mock.load("api/control.lua")
	return _G.AutoLootBots
end

local function unit(name)
	local key = mock.opaque_key(name)
	local carrying = false
	local u
	u = {
		_alive = true,
		key = function() return key end,
		position = function() return _G.Vector3(0, 0, 0) end,
		movement = function() return {
			carrying_bag = function() return carrying end,
			_carry_unit = nil,
		} end,
		character_damage = function() return {} end,
		brain = function() return {
			is_available_for_assignment = function() return true end,
			set_objective = function() end,
			objective = function() return nil end,
		} end,
	}
	u._set_carrying = function(v) carrying = v end
	return u
end

--============================================================================
-- identity
--============================================================================

T.test("version reports the contract version and the mod version separately", function()
	-- A provider negotiates against the CONTRACT, which moves far less often than
	-- the mod does. Collapsing them would make every release look breaking.
	local ALB = load()
	ALB.VERSION = "5.7.0-dev"
	local v = ALB.api.version()
	T.eq(type(v.api), "number")
	T.eq(v.mod, "5.7.0-dev")
end)

T.test("version works before anything is initialised", function()
	local ALB = load()
	ALB.VERSION = nil
	T.eq(ALB.api.version().mod, "unknown")
end)

--============================================================================
-- shapes are always fully formed
--============================================================================

T.test("mission answers with a complete shape outside a heist", function()
	local ALB = load()
	local m = ALB.api.mission()
	T.eq(m.in_heist, false)
	T.eq(m.mode, "idle")
	T.eq(m.loud, false)
	T.eq(m.loose_bags, 0)
	T.eq(m.destinations, 0)
	T.eq(m.escape_available, false)
end)

T.test("mission reads the world snapshot when there is one", function()
	local ALB = load()
	ALB.world_model = { snapshot = function()
		return { in_heist = true, mode = "loud", loud = true,
			loot = { loose = 3 }, dests = 2, escape = { available = true } }
	end }
	local m = ALB.api.mission()
	T.eq(m.in_heist, true)
	T.eq(m.mode, "loud")
	T.eq(m.loose_bags, 3)
	T.eq(m.destinations, 2)
	T.eq(m.escape_available, true)
end)

T.test("a throwing world model still yields a usable mission", function()
	local ALB = load()
	ALB.world_model = { snapshot = function() error("snapshot blew up") end }
	T.eq(ALB.api.mission().in_heist, false)
end)

T.test("danger answers safe with no maps present", function()
	local ALB = load()
	local d = ALB.api.danger()
	T.eq(d.level, "safe")
	T.eq(d.intensity, 0)
	T.eq(d.elevated, false)
end)

T.test("every positional danger query answers zero with no maps", function()
	local ALB = load()
	local p = _G.Vector3(0, 0, 0)
	T.eq(ALB.api.danger_at(p), 0)
	T.eq(ALB.api.sustained_danger_at(p), 0)
	T.eq(ALB.api.predicted_danger_at(p), 0)
	T.eq(ALB.api.advantage_at(p), 0)
	T.eq(ALB.api.tension_at(p), 0)
	T.eq(#ALB.api.enemies(), 0)
end)

T.test("line_of_sight honours the caller's stated assumption", function()
	local ALB = load()
	local a, b = _G.Vector3(0, 0, 0), _G.Vector3(100, 0, 0)
	T.truthy(ALB.api.line_of_sight(a, b, true))
	T.falsy(ALB.api.line_of_sight(a, b, false))
end)

T.test("the collection queries answer with empty lists, never nil", function()
	local ALB = load()
	T.eq(#ALB.api.crew(), 0)
	T.eq(#ALB.api.tasks(), 0)
	T.eq(#ALB.api.carried(), 0)
	T.eq(#ALB.api.interactions(), 0)
	local r = ALB.api.reservations()
	T.eq(#r.bags, 0)
	T.eq(#r.claims, 0)
end)

T.test("resume_point always carries a kind", function()
	local ALB = load()
	T.eq(ALB.api.resume_point(nil).kind, "idle")
	T.eq(ALB.api.resume_point(unit("A")).kind, "idle")
end)

--============================================================================
-- no raw engine keys escape
--============================================================================

T.test("a crew row exposes a string key and the live unit, never a raw key", function()
	-- The unit is here because a combat AI has to act on something. The key is a
	-- string because raw keys are userdata: unsortable, unprintable, and ours.
	local ALB = load()
	local u = unit("A")
	ALB.bots.all_bots = function() return { u } end
	local row = ALB.api.crew()[1]
	T.truthy(row)
	T.eq(row.unit, u, "the unit itself must be reachable")
	T.eq(type(row.key), "string")
	T.falsy(mock.is_opaque_key(row.key), "a raw engine key leaked into the API")
end)

T.test("task rows carry only strings and numbers", function()
	local ALB = load()
	local bot_key, bag_key = mock.opaque_key("A"), mock.opaque_key("bag1")
	ALB.jobs = { by_bot = { [bot_key] = {
		id = 7, bag_key = bag_key, phase = "deliver",
		dest = { kind = "escape" }, deliver_attempts = 2,
	} } }
	local row = ALB.api.tasks()[1]
	T.eq(row.id, 7)
	T.eq(type(row.bot), "string")
	T.eq(type(row.bag), "string")
	T.eq(row.phase, "deliver")
	T.eq(row.destination, "escape")
	T.eq(row.attempts, 2)
	T.falsy(mock.is_opaque_key(row.bot))
	T.falsy(mock.is_opaque_key(row.bag))
end)

T.test("reservation rows are sortable and printable", function()
	-- The failure being prevented: a caller iterates the listing, sorts it, and
	-- crashes because the identifiers are userdata with no `<` operator.
	local ALB = load()
	ALB.assignment = { reserved = { [mock.opaque_key("bagA")] = mock.opaque_key("botA") } }
	ALB.blackboard:claim(mock.opaque_key("drill1"), mock.opaque_key("botB"),
		{ intent = "fix_drill", since = 5 })
	local r = ALB.api.reservations()
	T.eq(#r.bags, 1)
	T.eq(#r.claims, 1)
	T.eq(type(r.bags[1].bag), "string")
	T.eq(type(r.claims[1].resource), "string")
	T.eq(r.claims[1].intent, "fix_drill")
	local ok = pcall(function()
		table.sort(r.claims, function(a, b) return a.resource < b.resource end)
	end)
	T.truthy(ok, "the API handed back something that cannot be sorted")
end)

T.test("carried rows name the bag without handing over the bag unit", function()
	local ALB = load()
	local u = unit("A")
	local bag_key = mock.opaque_key("bag9")
	ALB.bots.carrying_bots = function() return { u } end
	ALB.jobs = { by_bot = { [u:key()] = { id = 1, bag_key = bag_key, phase = "deliver" } } }
	local row = ALB.api.carried()[1]
	T.eq(row.unit, u)
	T.eq(type(row.bag), "string")
	T.eq(row.phase, "deliver")
end)

--============================================================================
-- answers are copies
--============================================================================

T.test("mutating a returned task row cannot corrupt the job", function()
	local ALB = load()
	local bot_key = mock.opaque_key("A")
	local job = { id = 1, bag_key = "bag", phase = "pickup" }
	ALB.jobs = { by_bot = { [bot_key] = job } }
	local rows = ALB.api.tasks()
	rows[1].phase = "vandalised"
	rows[1].id = 999
	T.eq(job.phase, "pickup", "the internal job was modified through the API")
	T.eq(job.id, 1)
end)

T.test("two calls hand back independent tables", function()
	local ALB = load()
	ALB.bots.all_bots = function() return { unit("A") } end
	local first, second = ALB.api.crew(), ALB.api.crew()
	T.falsy(rawequal(first, second), "the API handed out the same table twice")
	first[1].role = "tampered"
	T.eq(second[1].role, nil)
end)

T.test("mutating a returned reservation listing cannot reach the blackboard", function()
	local ALB = load()
	local resource = mock.opaque_key("drill1")
	ALB.blackboard:claim(resource, mock.opaque_key("botB"), { intent = "fix_drill" })
	local r = ALB.api.reservations()
	r.claims[1] = nil
	T.truthy(ALB.blackboard:is_claimed(resource), "the claim survived, as it must")
end)

--============================================================================
-- the read half changes nothing
--============================================================================

T.test("reading state never suspends, claims or issues anything", function()
	local ALB = load()
	local u = unit("A")
	ALB.bots.all_bots = function() return { u } end
	ALB.bots.carrying_bots = function() return { u } end
	ALB.api.version(); ALB.api.mission(); ALB.api.crew(); ALB.api.bot(u)
	ALB.api.tasks(); ALB.api.reservations(); ALB.api.interactions(); ALB.api.carried()
	ALB.api.danger(); ALB.api.enemies(); ALB.api.resume_point(u)
	T.eq(ALB.suspension:count(), 0, "a read changed the suspension state")
	T.falsy(ALB.suspension:is_suspended(u:key()))
end)

--============================================================================
-- the control half
--============================================================================

T.test("request_suspend suspends and the token releases", function()
	local ALB = load()
	local u = unit("A")
	local token = ALB.api.request_suspend(u, { reason = "fight", provider = "p1", now = 1 })
	T.truthy(token)
	T.truthy(ALB.api.is_suspended(u))
	T.falsy(ALB.bots.can_take_new_job(u), "a suspended bot must leave the loot pool")
	T.truthy(ALB.api.release_suspend(token, { now = 2 }))
	T.falsy(ALB.api.is_suspended(u))
	T.truthy(ALB.bots.can_take_new_job(u))
end)

T.test("is_suspended names the reason and the provider", function()
	local ALB = load()
	local u = unit("A")
	ALB.api.request_suspend(u, { reason = "taking fire", provider = "some_mod", now = 0 })
	local yes, reason, provider = ALB.api.is_suspended(u)
	T.truthy(yes)
	T.eq(reason, "taking fire")
	T.eq(provider, "some_mod")
end)

T.test("suspend_crew covers bots the caller never enumerated", function()
	local ALB = load()
	local a, b = unit("A"), unit("B")
	local token = ALB.api.suspend_crew({ reason = "assault", provider = "p1", now = 0 })
	T.truthy(ALB.api.is_suspended(a))
	T.truthy(ALB.api.is_suspended(b))
	ALB.api.release_suspend(token)
	T.falsy(ALB.api.is_suspended(a))
end)

T.test("release_all_for frees exactly one provider's holds", function()
	local ALB = load()
	local a, b = unit("A"), unit("B")
	ALB.api.request_suspend(a, { provider = "dead", now = 0 })
	ALB.api.request_suspend(b, { provider = "dead", now = 0 })
	local kept = ALB.api.request_suspend(a, { provider = "live", now = 0 })
	T.eq(ALB.api.release_all_for("dead"), 2)
	T.falsy(ALB.api.is_suspended(b))
	T.truthy(ALB.api.is_suspended(a), "the other provider's hold must survive")
	ALB.api.release_suspend(kept)
end)

T.test("control calls tolerate junk without raising", function()
	-- Another mod's mistake must not become a crash inside a pcall-guarded tick.
	local ALB = load()
	T.eq(ALB.api.request_suspend(nil, {}), nil)
	T.eq(ALB.api.request_suspend({}, {}), nil)
	T.falsy(ALB.api.release_suspend(nil))
	T.falsy(ALB.api.release_suspend({ id = 12345 }))
	T.eq(ALB.api.release_all_for(nil), 0)
	T.falsy(ALB.api.is_suspended(nil))
end)

T.test("suspension_count reports live holds", function()
	local ALB = load()
	local a, b = unit("A"), unit("B")
	T.eq(ALB.api.suspension_count(), 0)
	ALB.api.request_suspend(a, { provider = "p", now = 0 })
	ALB.api.request_suspend(b, { provider = "p", now = 0 })
	T.eq(ALB.api.suspension_count(), 2)
	ALB.api.release_all_for("p")
	T.eq(ALB.api.suspension_count(), 0)
end)

T.test("the control API exposes no way to touch loot, claims or interactions", function()
	-- The supported write surface is suspension and nothing else. A provider that
	-- could cancel a job or release a reservation could lose a bag in a way nothing
	-- afterwards could account for.
	local ALB = load()
	local forbidden = {
		"cancel_job", "finish_job", "release_reservation", "release_claim",
		"set_objective", "assign", "drop_bag", "fail_interaction", "reset",
	}
	for _, name in ipairs(forbidden) do
		T.eq(ALB.api[name], nil, "ALB.api." .. name .. " must not exist")
	end
end)
