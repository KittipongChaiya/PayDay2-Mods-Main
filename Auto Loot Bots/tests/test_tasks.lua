-- Auto Loot Bots :: unit tests for the generalised task-type registry (v4 core)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("tasks/task.lua")
	return _G.AutoLootBots.tasks
end

local function type_desc(id, cands)
	return {
		id = id,
		candidates = function(_ctx) return cands or {} end,
		cost = function(_bot, cand, _ctx) return cand.c or 0 end,
		execute = function(_bot, _cand) return true end,
	}
end

T.test("with no registered types, candidates() is empty and count() is zero", function()
	local TK = load()
	T.eq(TK:count(), 0)
	T.eq(#TK:candidates({}), 0)
end)

T.test("register_type rejects a descriptor missing required fields", function()
	local TK = load()
	TK:register_type({ id = "bad" }) -- no candidates/cost/execute
	T.eq(TK:count(), 0)
	TK:register_type({ candidates = function() end, cost = function() end, execute = function() end }) -- no id
	T.eq(TK:count(), 0)
end)

T.test("a registered type is retrievable and listed", function()
	local TK = load()
	local d = type_desc("drill")
	TK:register_type(d)
	T.eq(TK:count(), 1)
	T.eq(TK:get("drill"), d)
	T.eq(#TK:types(), 1)
end)

T.test("candidates aggregates across types and tags each with its type id", function()
	local TK = load()
	TK:register_type(type_desc("drill", { { id = "d1" }, { id = "d2" } }))
	TK:register_type(type_desc("ecm", { { id = "e1" } }))
	local cands = TK:candidates({})
	T.eq(#cands, 3)
	local by_type = {}
	for _, c in ipairs(cands) do by_type[c.type] = (by_type[c.type] or 0) + 1 end
	T.eq(by_type.drill, 2)
	T.eq(by_type.ecm, 1)
end)

T.test("a type whose candidates fn throws is skipped; others still contribute", function()
	local TK = load()
	TK:register_type({
		id = "boom", cost = function() return 0 end, execute = function() end,
		candidates = function() error("sensor blew up") end,
	})
	TK:register_type(type_desc("ecm", { { id = "e1" } }))
	local cands = TK:candidates({})
	T.eq(#cands, 1)
	T.eq(cands[1].type, "ecm")
end)

T.test("a disabled type contributes no candidates", function()
	local TK = load()
	local d = type_desc("drill", { { id = "d1" } })
	d.enabled = false
	TK:register_type(d)
	T.eq(#TK:candidates({}), 0)
end)

T.test("enabled may be a predicate evaluated per candidates() call", function()
	local TK = load()
	local on = false
	local d = type_desc("drill", { { id = "d1" } })
	d.enabled = function(_ctx) return on end
	TK:register_type(d)
	T.eq(#TK:candidates({}), 0)
	on = true
	T.eq(#TK:candidates({}), 1)
end)

T.test("cost delegates to the type and is guarded (nil on error)", function()
	local TK = load()
	TK:register_type(type_desc("drill", { { id = "d1", c = 7 } }))
	local cand = TK:candidates({})[1]
	T.eq(TK:cost("bot", cand, {}), 7)
	TK:register_type({
		id = "err", candidates = function() return { {} } end,
		cost = function() error("no route") end, execute = function() end,
	})
	local bad = nil
	for _, c in ipairs(TK:candidates({})) do if c.type == "err" then bad = c end end
	T.eq(TK:cost("bot", bad, {}), nil)
end)

T.test("can_assign defaults to true, is honoured when present, and is guarded", function()
	local TK = load()
	local d = type_desc("drill", { { id = "d1" } })
	TK:register_type(d)
	local cand = TK:candidates({})[1]
	T.truthy(TK:can_assign("bot", cand, {}))
	d.can_assign = function() return false end
	T.falsy(TK:can_assign("bot", cand, {}))
	d.can_assign = function() error("boom") end
	T.falsy(TK:can_assign("bot", cand, {}))
end)

T.test("execute delegates to the type and is guarded (false on error)", function()
	local TK = load()
	TK:register_type(type_desc("drill", { { id = "d1" } }))
	local cand = TK:candidates({})[1]
	T.truthy(TK:execute("bot", cand))
	TK:register_type({
		id = "err", candidates = function() return { {} } end,
		cost = function() return 0 end, execute = function() error("engine") end,
	})
	local bad
	for _, c in ipairs(TK:candidates({})) do if c.type == "err" then bad = c end end
	T.falsy(TK:execute("bot", bad))
end)

T.test("any_enabled reflects whether some registered type is enabled", function()
	local TK = load()
	T.falsy(TK:any_enabled({}))                 -- nothing registered
	TK:register_type(type_desc("a"))            -- no `enabled` field -> enabled
	T.truthy(TK:any_enabled({}))
	TK:clear()
	local d = type_desc("b"); d.enabled = false
	TK:register_type(d)
	T.falsy(TK:any_enabled({}))                 -- only a disabled type
end)

T.test("register_type is idempotent by id -- the latest descriptor replaces", function()
	local TK = load()
	TK:register_type(type_desc("drill", { { id = "old" } }))
	TK:register_type(type_desc("drill", { { id = "new" } }))
	T.eq(TK:count(), 1)
	T.eq(TK:candidates({})[1].id, "new")
end)
