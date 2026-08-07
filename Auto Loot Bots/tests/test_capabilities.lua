-- Auto Loot Bots :: unit tests for the capability-probe layer (v4 core)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/capabilities.lua")

local ALB = _G.AutoLootBots
local CAP = ALB.capabilities

T.test("an unregistered capability is unsupported", function()
	CAP:reset()
	T.falsy(CAP:supported("never_registered"))
end)

T.test("detect is required: a registered probe is unsupported until detect() runs", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = ALB and _G.AutoLootBots.capabilities
	CAP:register("thing", function() return true end)
	T.falsy(CAP:supported("thing"))
	CAP:detect()
	T.truthy(CAP:supported("thing"))
end)

T.test("a probe returning falsy marks the capability unsupported", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("missing_api", function() return nil end)
	CAP:detect()
	T.falsy(CAP:supported("missing_api"))
end)

T.test("a probe that throws is caught and treated as unsupported, without stopping others", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("boom", function() error("no such global") end)
	CAP:register("fine", function() return true end)
	CAP:detect()
	T.falsy(CAP:supported("boom"))
	T.truthy(CAP:supported("fine"))
end)

T.test("a non-boolean truthy probe result is normalised to supported=true", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("obj", function() return { some = "table" } end)
	CAP:detect()
	T.eq(CAP:supported("obj"), true)
end)

T.test("register is idempotent by name -- the latest probe wins", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("x", function() return true end)
	CAP:register("x", function() return false end)
	CAP:detect()
	T.falsy(CAP:supported("x"))
end)

T.test("report lists every detected capability as name -> boolean", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("a", function() return true end)
	CAP:register("b", function() return false end)
	CAP:detect()
	local rep = CAP:report()
	T.eq(rep.a, true)
	T.eq(rep.b, false)
end)

T.test("reset clears detection results but keeps registrations (re-detect restores)", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("core/capabilities.lua")
	local CAP = _G.AutoLootBots.capabilities
	CAP:register("y", function() return true end)
	CAP:detect()
	T.truthy(CAP:supported("y"))
	CAP:reset()
	T.falsy(CAP:supported("y"))
	CAP:detect()
	T.truthy(CAP:supported("y"))
end)
