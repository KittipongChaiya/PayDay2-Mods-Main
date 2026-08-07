-- Auto Loot Bots :: the ALB.combat deprecation shim (v5.7)
--
-- `ALB.combat` was a reachable global for five versions, so v5.7 leaves it in
-- place forwarding to the modules its contents moved to. The substantive tests
-- for those contents live in tests/test_placement.lua and tests/test_survival.lua;
-- what is checked here is only that the old surface still works, still returns
-- exactly what the new one does, and says so once in the log.
--
-- When the shim is retired -- the condition is written at the top of
-- lua/combat.lua -- this file goes with it.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("intel/danger.lua")
	mock.load("nav/placement.lua")
	mock.load("survival/safety.lua")
	mock.load("combat.lua")
	return _G.AutoLootBots
end

local function P(x, y) return _G.Vector3(x, y or 0, 0) end

T.test("the shim still exposes every v5.6 entry point", function()
	local ALB = load()
	for _, name in ipairs({ "centroid", "spread_point", "spread_index", "separate",
		"is_elevated", "pick_cover" }) do
		T.eq(type(ALB.combat[name]), "function", "ALB.combat." .. name .. " disappeared")
	end
end)

T.test("centroid forwards to survival.crew_centre", function()
	local ALB = load()
	local pts = { P(0), P(100), P(200) }
	local via_shim = ALB.combat.centroid(pts)
	local direct = ALB.survival.crew_centre(pts)
	T.eq(via_shim.x, direct.x)
	T.eq(via_shim.y, direct.y)
	T.eq(via_shim.z, direct.z)
end)

T.test("pick_cover forwards to survival.retreat_point", function()
	local ALB = load()
	local pts = { P(0), P(100), P(3000) }
	local danger = function(p) return p.x end
	local via_shim = ALB.combat.pick_cover(pts, danger, P(0), { max_dist = 2000 })
	local direct = ALB.survival.retreat_point(pts, danger, P(0), { max_dist = 2000 })
	T.eq(via_shim, direct, "the shim must return the identical point")
end)

T.test("the spacing helpers forward to placement", function()
	local ALB = load()
	local base = _G.Vector3(500, 500, 25)
	local shim_point = ALB.combat.spread_point(base, 2, 4, 200)
	local direct_point = ALB.placement.spread_point(base, 2, 4, 200)
	T.eq(shim_point.x, direct_point.x)
	T.eq(shim_point.y, direct_point.y)

	local keys = { mock.opaque_key("A"), mock.opaque_key("B") }
	T.eq(ALB.combat.spread_index(keys[2], keys), ALB.placement.spread_index(keys[2], keys))

	local claims = { _G.Vector3(1000, 0, 0) }
	local shim_sep = ALB.combat.separate(_G.Vector3(1050, 0, 0), claims, { gap = 300 })
	local direct_sep = ALB.placement.separate(_G.Vector3(1050, 0, 0), claims, { gap = 300 })
	T.eq(shim_sep.x, direct_sep.x)
	T.eq(shim_sep.y, direct_sep.y)
end)

T.test("is_elevated forwards to the danger authority", function()
	local ALB = load()
	for _, level in ipairs({ "safe", "low", "medium", "high" }) do
		T.eq(ALB.combat.is_elevated(level), ALB.danger.is_elevated(level), "level " .. level)
	end
end)

T.test("the deprecation notice is logged once, not once per call", function()
	-- These sit on paths that run several times a second. A notice per call would
	-- bury the log, which is how a warning stops being read.
	local ALB = load()
	ALB.settings = { log_level = 3 }
	ALB.logger:configure()
	mock.clear_log()
	for _ = 1, 20 do
		ALB.combat.centroid({ P(0) })
		ALB.combat.is_elevated("high")
	end
	local notices = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find("deprecated", 1, true) then notices = notices + 1 end
	end
	T.eq(notices, 1, "expected exactly one deprecation notice, got " .. notices)
end)

T.test("the shim never influences control flow", function()
	-- The log call inside it is a statement. If a logging failure could change what
	-- the shim returns, the deprecation notice would become a behaviour change.
	local ALB = load()
	ALB.logger = nil
	T.eq(ALB.combat.is_elevated("high"), true, "the shim must work with no logger at all")
end)
