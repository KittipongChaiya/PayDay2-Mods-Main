-- Civilian Intelligence :: runtime feature detection
--
-- The mod hooks eight vanilla functions across four classes. A game update, a
-- different civilian logic set, or another mod that replaced one of them must cost
-- exactly the feature that needed it -- never a crash, and never a hook installed
-- against a method that is not there.
--
-- probe() is pure: it inspects a globals-like table rather than reaching for _G, so
-- the whole degradation matrix is verified headless.

local T = _G.__CI_T
local mock = _G.__CI_mock

mock.install_engine()
local CI = mock.fresh_ci()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("core/capabilities.lua")
local CAP = CI.capabilities

-- A globals table carrying every class and method the mod knows how to use.
local function full_globals()
	local function stub() end
	return {
		Hooks = { PreHook = stub, PostHook = stub, Add = stub },
		CivilianLogicIdle = { on_alert = stub, on_intimidated = stub },
		CivilianLogicFlee = {
			enter = stub, on_alert = stub, schedule_run_away_clbk = stub,
		},
		CivilianLogicSurrender = { on_alert = stub, _delayed_intimidate_clbk = stub },
		EnemyManager = { reschedule_delayed_clbk = stub },
	}
end

--============================================================================
-- the shape of the matrix
--============================================================================

T.test("every feature declares at least one requirement", function()
	local n = 0
	for name, reqs in pairs(CAP.REQUIREMENTS) do
		n = n + 1
		T.eq(type(name), "string", "a feature is named by a string")
		T.gte(#reqs, 1, name .. " must declare at least one {class, method} requirement")
		for _, req in ipairs(reqs) do
			T.eq(type(req[1]), "string", name .. ": the class name must be a string")
			T.eq(type(req[2]), "string", name .. ": the method name must be a string")
		end
	end
	T.gte(n, 4, "the mod is expected to declare a real set of features")
end)

T.test("the features the mod is built around are declared", function()
	for _, name in ipairs({
		"perception", "react_delay", "report_delay", "evacuation", "compliance",
	}) do
		T.neq(CAP.REQUIREMENTS[name], nil, "REQUIREMENTS is missing '" .. name .. "'")
	end
end)

--============================================================================
-- a complete game build
--============================================================================

T.test("a complete game build offers every feature", function()
	local probe = CAP.probe(full_globals())
	T.truthy(probe.ok, "the probe reports the mod is usable")
	T.truthy(probe.hooks, "the hook surface was found")
	for name in pairs(CAP.REQUIREMENTS) do
		T.truthy(probe.features[name], name .. " should be available on a complete build")
	end
	T.truthy(CAP.any(probe), "any() agrees")
end)

T.test("the probe reports a value for every feature, present or not", function()
	-- Consumers index probe.features directly; a missing key would read as nil and
	-- be indistinguishable from "not detected yet".
	local probe = CAP.probe({})
	for name in pairs(CAP.REQUIREMENTS) do
		T.eq(type(probe.features[name]), "boolean", name .. " must be reported as a boolean")
	end
end)

--============================================================================
-- degradation
--============================================================================

T.test("without a hook surface nothing at all is claimed", function()
	local g = full_globals()
	g.Hooks = nil
	local probe = CAP.probe(g)
	T.falsy(probe.hooks, "no hook surface")
	T.falsy(probe.ok, "and therefore nothing usable")
	T.falsy(CAP.any(probe), "no feature is claimed")
end)

T.test("half a hook surface is no hook surface", function()
	local g = full_globals()
	g.Hooks = { PreHook = function() end } -- no PostHook
	local probe = CAP.probe(g)
	T.falsy(probe.hooks, "both hook kinds are required")
	T.falsy(probe.ok, "so nothing is usable")
end)

T.test("a garbage globals table is refused rather than indexed", function()
	for _, bad in ipairs({ 12, "globals", true }) do
		local probe = CAP.probe(bad)
		T.falsy(probe.ok, "a " .. type(bad) .. " yields nothing usable")
		T.eq(type(probe.features), "table", "and still returns a complete shape")
	end
	local probe = CAP.probe(nil)
	T.falsy(probe.ok, "nil yields nothing usable")
end)

T.test("losing one method costs exactly the features that needed it", function()
	local g = full_globals()
	g.CivilianLogicSurrender._delayed_intimidate_clbk = nil
	local probe = CAP.probe(g)
	T.falsy(probe.features.compliance, "compliance needed the intimidate callback")
	T.truthy(probe.features.perception, "perception did not")
	T.truthy(probe.features.evacuation, "and neither did evacuation")
	T.truthy(probe.ok, "the mod is still worth installing")
end)

T.test("losing the rescheduler costs every timing lever but not the rest", function()
	local g = full_globals()
	g.EnemyManager = nil
	local probe = CAP.probe(g)
	T.falsy(probe.features.react_delay, "react_delay cannot reschedule")
	T.falsy(probe.features.report_delay, "report_delay cannot reschedule")
	T.falsy(probe.features.evacuation, "evacuation cannot reschedule")
	T.truthy(probe.features.perception, "but the civilian still perceives")
	T.truthy(probe.features.compliance, "and intimidation still varies")
end)

T.test("a method that is present but not a function does not count", function()
	local g = full_globals()
	g.CivilianLogicSurrender._delayed_intimidate_clbk = "definitely not a function"
	T.falsy(CAP.probe(g).features.compliance, "a non-function is not a hookable method")
end)

T.test("without perception the mod stands down entirely", function()
	-- Every other feature acts on a decision that perception produces. With no way
	-- to observe a civilian's alerts there is nothing to decide, whatever else the
	-- game still offers.
	local g = full_globals()
	g.CivilianLogicIdle = nil
	g.CivilianLogicFlee.on_alert = nil
	g.CivilianLogicSurrender.on_alert = nil
	local probe = CAP.probe(g)
	T.falsy(probe.features.perception, "perception is gone")
	T.falsy(probe.ok, "so the mod declines to install anything")
end)

T.test("only the idle alert hook is load-bearing", function()
	-- A civilian starts idle, and that is where both its first perception and its
	-- escalation happen. Every other vantage point is feature-detected individually,
	-- so losing one costs that vantage point rather than the mod.
	local g = full_globals()
	g.CivilianLogicFlee = nil
	g.CivilianLogicSurrender = nil
	local probe = CAP.probe(g)
	T.truthy(probe.ok, "the mod still installs against the idle logic alone")
	T.truthy(probe.features.perception, "and still perceives")
end)
