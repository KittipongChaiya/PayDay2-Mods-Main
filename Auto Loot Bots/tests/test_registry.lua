-- Auto Loot Bots :: unit tests for the manager registry (core/registry.lua)

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua"); mock.load("log.lua")
mock.load("core/manager.lua")
mock.load("core/registry.lua")

local ALB = _G.AutoLootBots
local R = ALB.registry

-- Build a manager that records lifecycle calls into `log`.
local function fake(name, log)
	local m = ALB.Manager.new(name)
	function m:on_start() log[#log + 1] = self.name .. ":start" end
	function m:on_stop() log[#log + 1] = self.name .. ":stop" end
	function m:tick() log[#log + 1] = self.name .. ":tick" end
	return m
end

T.test("register is idempotent by name", function()
	R:clear()
	local a = ALB.Manager.new("x")
	local b = ALB.Manager.new("x")
	R:register(a)
	local got = R:register(b)
	T.eq(R:count(), 1)
	T.eq(got, a) -- returns the already-registered manager
end)

T.test("init runs immediately on register", function()
	R:clear()
	local ran = false
	local m = ALB.Manager.new("i")
	function m:init() ran = true end
	R:register(m)
	T.truthy(ran)
end)

T.test("get returns the registered manager", function()
	R:clear()
	local m = ALB.Manager.new("findme")
	R:register(m)
	T.eq(R:get("findme"), m)
	T.eq(R:get("missing"), nil)
end)

T.test("start/tick/stop broadcast in registration order", function()
	R:clear()
	local log = {}
	R:register(fake("a", log))
	R:register(fake("b", log))
	R:start()
	R:tick(1)
	R:stop()
	T.eq(table.concat(log, ","), "a:start,b:start,a:tick,b:tick,a:stop,b:stop")
end)

T.test("disabled managers are skipped for start/tick", function()
	R:clear()
	local log = {}
	local m = fake("d", log)
	m.enabled = false
	R:register(m)
	R:start()
	R:tick(1)
	T.eq(#log, 0)
end)

T.test("a throwing manager does not break the broadcast", function()
	R:clear()
	local log = {}
	local bad = ALB.Manager.new("bad")
	function bad:tick() error("boom") end
	R:register(bad)
	R:register(fake("good", log))
	R:tick(1) -- must not raise
	T.eq(table.concat(log, ","), "good:tick")
end)

T.test("register rejects a nameless manager", function()
	R:clear()
	T.raises(function() R:register({}) end)
end)
