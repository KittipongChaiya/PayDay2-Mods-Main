-- Auto Loot Bots :: unit tests for autonomous recovery (v5 execution)
--
-- The v4.1 watchdog names a problem and stops there. This layer repairs the two
-- failures that can be fixed safely from inside the mod: a claim nobody is
-- progressing, and a disagreement between the blackboard's two claim indexes.
--
-- Half of these tests are about what it must NOT do. A recovery layer that
-- over-reaches is worse than none: it fights the systems that own the work, and
-- the resulting bug looks like the AI randomly abandoning things.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("config.lua")
	mock.load("sensors.lua")
	mock.load("managers/recovery.lua")
	local ALB = _G.AutoLootBots
	ALB.settings.autonomous_recovery = true
	return ALB
end

-- Drive past the sweep interval.
local function sweep(ALB, t)
	ALB.recovery._next = 0
	ALB.recovery:tick(t or 0)
end

--== selection (pure) ========================================================

T.test("releases are bounded per sweep", function()
	local ALB = load()
	local stale = {}
	for i = 1, 10 do stale[i] = { resource = "r" .. i, owner = "o", age = i } end
	T.eq(#ALB.recovery.select_releases(stale, 2), 2,
		"handing a dozen targets back at once would cause a stampede")
end)

T.test("the oldest claims are released first", function()
	local ALB = load()
	local picked = ALB.recovery.select_releases({
		{ resource = "young", owner = "o", age = 10 },
		{ resource = "ancient", owner = "o", age = 300 },
		{ resource = "middle", owner = "o", age = 60 },
	}, 1)
	T.eq(picked[1].resource, "ancient", "the oldest is the most certainly abandoned")
end)

T.test("selection is deterministic when ages tie", function()
	local ALB = load()
	local stale = {
		{ resource = "b", owner = "o", age = 50 },
		{ resource = "a", owner = "o", age = 50 },
	}
	local first = ALB.recovery.select_releases(stale, 1)[1].resource
	for _ = 1, 10 do
		T.eq(ALB.recovery.select_releases(stale, 1)[1].resource, first)
	end
end)

T.test("selection never orders engine keys", function()
	local ALB = load()
	local stale = {
		{ resource = mock.opaque_key("r1"), owner = mock.opaque_key("o"), age = 50 },
		{ resource = mock.opaque_key("r2"), owner = mock.opaque_key("o"), age = 50 },
	}
	local ok, err = pcall(function() return ALB.recovery.select_releases(stale, 2) end)
	T.truthy(ok, "recovery ordered raw engine keys: " .. tostring(err))
end)

--== stale claims ============================================================

T.test("a claim with no progress for a long time is released", function()
	local ALB = load()
	ALB.blackboard:claim("drill1", "botA", { intent = "drill_repair", since = 0 })
	sweep(ALB, 100)
	T.falsy(ALB.blackboard:is_claimed("drill1"), "an abandoned target must return to the pool")
	T.eq(ALB.recovery:counts().stale_claims_released, 1)
end)

T.test("a claim that is progressing is left alone", function()
	local ALB = load()
	ALB.blackboard:claim("drill1", "botA", { since = 0 })
	ALB.blackboard:touch("drill1", 95)
	sweep(ALB, 100)
	T.truthy(ALB.blackboard:is_claimed("drill1"), "a long job is not an abandoned one")
end)

T.test("a young claim is left alone", function()
	local ALB = load()
	ALB.blackboard:claim("drill1", "botA", { since = 90 })
	sweep(ALB, 100)
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

T.test("a v4 claim carrying no timestamp is NEVER aged out", function()
	-- Every pre-v5 call site claims with two arguments. Ageing those from an
	-- assumed zero would have recovery release the entire existing system on its
	-- first sweep.
	local ALB = load()
	ALB.blackboard:claim("drill1", "botA")
	sweep(ALB, 99999)
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

--== index repair ============================================================

T.test("a claim missing from the owner index is repaired", function()
	-- A resource claimed by somebody who does not know they hold it can never be
	-- released by its owner, so it is locked for the rest of the heist.
	local ALB = load()
	local bb = ALB.blackboard
	bb:claim("drill1", "botA")
	bb._owned["botA"] = nil                       -- corrupt one side
	sweep(ALB, 1)
	T.eq(bb:count_by("botA"), 1, "the index must be rebuilt from the owner map")
	T.eq(ALB.recovery:counts().claim_indexes_repaired, 1)
end)

T.test("a resource listed under an owner who no longer holds it is repaired", function()
	local ALB = load()
	local bb = ALB.blackboard
	bb:claim("drill1", "botA")
	bb._owned["botB"] = { ghost = true }          -- corrupt the other direction
	sweep(ALB, 1)
	T.eq(bb:count_by("botB"), 0, "a phantom claim keeps a bot looking busy forever")
end)

T.test("a consistent blackboard is not touched", function()
	local ALB = load()
	ALB.blackboard:claim("drill1", "botA")
	sweep(ALB, 1)
	T.eq(ALB.recovery:counts().claim_indexes_repaired, nil, "nothing to repair")
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

--== restraint: what it must NOT do ==========================================

T.test("recovery never touches loot jobs", function()
	-- The job state machine owns those, with its own bounds. A second actor
	-- reaching in produces exactly the two-things-fighting bug this mod keeps
	-- having to diagnose.
	local ALB = load()
	local touched = false
	ALB.jobs = {
		by_bot = { A = { phase = "deliver" } },
		reconcile = function() touched = true end,
		_recover_and_finish = function() touched = true end,
		reissue_current = function() touched = true end,
	}
	ALB.blackboard:claim("drill1", "botA", { since = 0 })
	sweep(ALB, 100)
	T.falsy(touched, "recovery releases reservations; it does not cancel work")
end)

T.test("recovery never moves a bot", function()
	local ALB = load()
	local moved = false
	ALB.behavior = { _reposition = function() moved = true end }
	ALB.blackboard:claim("drill1", "botA", { since = 0 })
	sweep(ALB, 100)
	T.falsy(moved)
end)

--== gating + lifecycle ======================================================

T.test("a disabled recovery layer repairs nothing", function()
	local ALB = load()
	ALB.settings.autonomous_recovery = false
	ALB.blackboard:claim("drill1", "botA", { since = 0 })
	sweep(ALB, 100)
	T.truthy(ALB.blackboard:is_claimed("drill1"))
end)

T.test("sweeps are throttled rather than run every scan", function()
	local ALB = load()
	local n = 0
	ALB.blackboard.stale_claims = function() n = n + 1; return {} end
	ALB.recovery._next = 0
	ALB.recovery:tick(0)
	ALB.recovery:tick(0.4)
	ALB.recovery:tick(1.0)
	T.eq(n, 1)
	ALB.recovery:tick(100)
	T.eq(n, 2)
end)

T.test("a throwing blackboard does not abort the sweep", function()
	local ALB = load()
	ALB.blackboard.stale_claims = function() error("boom") end
	local ok = pcall(function() sweep(ALB, 100) end)
	T.truthy(ok)
end)

T.test("counts are reported for the debug dump", function()
	local ALB = load()
	ALB.blackboard:claim("d1", "botA", { since = 0 })
	sweep(ALB, 100)
	local counts = ALB.recovery:counts()
	T.eq(type(counts.stale_claims_released), "number",
		"a climbing count means something upstream is broken and this is masking it")
end)

T.test("on_stop clears the counters", function()
	local ALB = load()
	ALB.blackboard:claim("d1", "botA", { since = 0 })
	sweep(ALB, 100)
	ALB.recovery:on_stop()
	T.eq(next(ALB.recovery:counts()), nil)
end)

T.test("recovery registers itself as a manager", function()
	local ALB = load()
	local found = false
	for _, m in ipairs(ALB.registry:all()) do
		if m.name == "recovery" then found = true end
	end
	T.truthy(found)
end)
