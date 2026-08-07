-- Auto Loot Bots :: unit tests for the shared coordination blackboard (v4 core)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/blackboard.lua")

local ALB = _G.AutoLootBots
local BB = ALB.blackboard

local function fresh()
	BB:reset()
end

T.test("facts: set/get/clear round-trip", function()
	fresh()
	T.eq(BB:get("danger_level"), nil)
	BB:set("danger_level", 3)
	T.eq(BB:get("danger_level"), 3)
	BB:clear("danger_level")
	T.eq(BB:get("danger_level"), nil)
end)

T.test("claim: a free resource is granted and records its owner", function()
	fresh()
	T.truthy(BB:claim("drill_1", "botA"))
	T.eq(BB:owner_of("drill_1"), "botA")
	T.truthy(BB:is_claimed("drill_1"))
end)

T.test("claim: a resource owned by another is refused", function()
	fresh()
	T.truthy(BB:claim("drill_1", "botA"))
	T.falsy(BB:claim("drill_1", "botB"))
	T.eq(BB:owner_of("drill_1"), "botA")
end)

T.test("claim: re-claim by the same owner is idempotent (granted)", function()
	fresh()
	T.truthy(BB:claim("drill_1", "botA"))
	T.truthy(BB:claim("drill_1", "botA"))
	T.eq(BB:owner_of("drill_1"), "botA")
end)

T.test("release: frees a resource for another owner", function()
	fresh()
	BB:claim("ecm_1", "botA")
	BB:release("ecm_1")
	T.falsy(BB:is_claimed("ecm_1"))
	T.truthy(BB:claim("ecm_1", "botB"))
	T.eq(BB:owner_of("ecm_1"), "botB")
end)

T.test("claims_by: lists every resource an owner holds", function()
	fresh()
	BB:claim("a", "botA")
	BB:claim("b", "botA")
	BB:claim("c", "botB")
	local held = BB:claims_by("botA")
	table.sort(held)
	T.eq(#held, 2)
	T.eq(held[1], "a")
	T.eq(held[2], "b")
end)

T.test("release_all_by: drops every claim a departed owner held", function()
	fresh()
	BB:claim("a", "botA")
	BB:claim("b", "botA")
	BB:claim("c", "botB")
	BB:release_all_by("botA")
	T.falsy(BB:is_claimed("a"))
	T.falsy(BB:is_claimed("b"))
	T.truthy(BB:is_claimed("c"))
	T.eq(#BB:claims_by("botA"), 0)
end)

T.test("reset: clears all facts and claims", function()
	fresh()
	BB:set("k", 1)
	BB:claim("a", "botA")
	BB:reset()
	T.eq(BB:get("k"), nil)
	T.falsy(BB:is_claimed("a"))
end)

--============================================================================
-- v5: claim metadata, ageing and orphan detection
--============================================================================
-- v4 claims answer "is this taken, and by whom". That is enough to stop two bots
-- chasing one drill, but not enough to notice that a claim has been held for
-- twenty seconds by a bot that went down in the first two. These additions carry
-- the *when* and the *why* alongside the *who*, which is what lets the teamwork
-- layer reap a claim nobody is acting on.
--
-- All of it is additive: every two-argument claim() call in v4 still behaves
-- exactly as it did, which the first test below pins down.

T.test("v5: a two-argument claim still behaves exactly as it did in v4", function()
	fresh()
	T.truthy(BB:claim("a", "botA"))
	T.falsy(BB:claim("a", "botB"))
	T.truthy(BB:claim("a", "botA"), "re-claiming by the same owner is still idempotent")
	T.eq(BB:owner_of("a"), "botA")
	T.eq(BB:meta_of("a"), nil, "no metadata was supplied, so none is invented")
end)

T.test("v5: claim metadata is stored and readable", function()
	fresh()
	BB:claim("drill1", "botA", { intent = "fix_drill", eta = 4.5, since = 10 })
	local meta = BB:meta_of("drill1")
	T.eq(meta.intent, "fix_drill")
	T.eq(meta.eta, 4.5)
	T.eq(meta.since, 10)
end)

T.test("v5: metadata is dropped when the claim is released", function()
	fresh()
	BB:claim("drill1", "botA", { intent = "fix_drill", since = 1 })
	BB:release("drill1")
	T.eq(BB:meta_of("drill1"), nil, "stale metadata would outlive its claim")
end)

T.test("v5: re-claiming by the same owner refreshes the metadata", function()
	fresh()
	BB:claim("d", "botA", { intent = "fix_drill", since = 1 })
	BB:claim("d", "botA", { intent = "fix_drill", since = 1, eta = 2 })
	T.eq(BB:meta_of("d").eta, 2)
end)

T.test("v5: a refused claim does not overwrite the holder's metadata", function()
	fresh()
	BB:claim("d", "botA", { intent = "fix_drill", since = 1 })
	T.falsy(BB:claim("d", "botB", { intent = "steal_it", since = 9 }))
	T.eq(BB:meta_of("d").intent, "fix_drill")
end)

T.test("v5: count_by counts without allocating a list", function()
	fresh()
	BB:claim("a", "botA")
	BB:claim("b", "botA")
	BB:claim("c", "botB")
	T.eq(BB:count_by("botA"), 2)
	T.eq(BB:count_by("botB"), 1)
	T.eq(BB:count_by("nobody"), 0)
end)

T.test("v5: touch refreshes a claim's progress timestamp", function()
	fresh()
	BB:claim("d", "botA", { since = 0 })
	BB:touch("d", 12)
	T.eq(BB:meta_of("d").touched, 12)
end)

T.test("v5: touching an unclaimed resource is a no-op, not an error", function()
	fresh()
	BB:touch("nothing", 5)
	T.eq(BB:meta_of("nothing"), nil)
end)

T.test("v5: stale_claims reports claims older than the ttl", function()
	fresh()
	BB:claim("old", "botA", { since = 0 })
	BB:claim("new", "botB", { since = 9 })
	local stale = BB:stale_claims(10, 5)
	T.eq(#stale, 1)
	T.eq(stale[1].resource, "old")
	T.eq(stale[1].owner, "botA")
	T.eq(stale[1].age, 10)
end)

T.test("v5: a touched claim is not stale", function()
	-- Progress resets the clock: a long job is not a stuck one.
	fresh()
	BB:claim("d", "botA", { since = 0 })
	BB:touch("d", 9)
	T.eq(#BB:stale_claims(10, 5), 0)
end)

T.test("v5: a claim with no timestamp is never reported stale", function()
	-- v4 call sites pass no metadata. Ageing them from an assumed zero would
	-- declare every legacy claim stale on the first check.
	fresh()
	BB:claim("d", "botA")
	T.eq(#BB:stale_claims(1000, 5), 0)
end)

T.test("v5: orphan_claims reports claims whose owner is not in the live set", function()
	fresh()
	BB:claim("a", "botA")
	BB:claim("b", "ghost")
	local live = { botA = true }
	local orphans = BB:orphan_claims(live)
	T.eq(#orphans, 1)
	T.eq(orphans[1].resource, "b")
	T.eq(orphans[1].owner, "ghost")
end)

T.test("v5: orphan_claims refuses to answer for an empty live set", function()
	-- The dangerous case. If the roster could not be read, every claim looks
	-- orphaned -- and acting on that would release the whole crew's work at once.
	-- Refusing is the only safe answer.
	fresh()
	BB:claim("a", "botA")
	BB:claim("b", "botB")
	T.eq(#BB:orphan_claims({}), 0)
	T.eq(#BB:orphan_claims(nil), 0)
end)

T.test("v5: release_all_by drops every claim and its metadata", function()
	fresh()
	BB:claim("a", "botA", { since = 1 })
	BB:claim("b", "botA", { since = 2 })
	BB:claim("c", "botB", { since = 3 })
	BB:release_all_by("botA")
	T.eq(BB:count_by("botA"), 0)
	T.eq(BB:meta_of("a"), nil)
	T.eq(BB:meta_of("b"), nil)
	T.eq(BB:count_by("botB"), 1, "another owner's claims are untouched")
end)

T.test("v5: reset clears metadata along with the claims", function()
	fresh()
	BB:claim("a", "botA", { since = 1 })
	BB:reset()
	T.eq(BB:meta_of("a"), nil)
end)

T.test("v5: opaque engine keys work as owners and are never compared", function()
	-- unit:key() is userdata in-engine. The blackboard must index by it without
	-- ever ordering it -- see tests/support/mock_game.lua opaque_key.
	fresh()
	local a, b = mock.opaque_key("botA"), mock.opaque_key("botB")
	BB:claim("r1", a, { since = 0 })
	BB:claim("r2", b, { since = 0 })
	T.eq(BB:owner_of("r1"), a)
	T.eq(BB:count_by(a), 1)
	T.eq(#BB:stale_claims(100, 5), 2)
	T.eq(#BB:orphan_claims({ [a] = true }), 1, "b's claim is the orphan")
	BB:release_all_by(a)
	T.eq(BB:count_by(a), 0)
end)
