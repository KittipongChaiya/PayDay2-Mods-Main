-- Objective Intelligence Highlight :: failure containment

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.guard.reset_reports()
	mock.clear_log()
	return OIH
end

T.test("guard.call returns the wrapped function's result", function()
	local OIH = fresh()
	local ok, result = OIH.guard.call("t", function(a, b) return a + b end, 2, 3)
	T.truthy(ok, "call should report success")
	T.eq(result, 5, "result should pass through")
end)

T.test("guard.call contains errors instead of propagating them", function()
	local OIH = fresh()
	local ok, result = OIH.guard.call("boom", function() error("kaboom") end)
	T.falsy(ok, "call should report failure")
	T.eq(result, nil, "no result on failure")
end)

T.test("guard.call reports each call site only once", function()
	local OIH = fresh()
	for _ = 1, 5 do
		OIH.guard.call("noisy", function() error("again") end)
	end
	local lines = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find("noisy", 1, true) then lines = lines + 1 end
	end
	T.eq(lines, 1, "a repeatedly failing site logs once")
end)

T.test("guard.call tolerates a non-function", function()
	local OIH = fresh()
	local ok = OIH.guard.call("nofn", nil)
	T.falsy(ok, "nil callable is a contained failure, not a crash")
end)

T.test("guard.wrap produces a callback that never raises", function()
	local OIH = fresh()
	local cb = OIH.guard.wrap("wrapped", function() error("inside") end)
	cb(1, 2, 3)
	T.truthy(true, "reaching here means the error was contained")
end)

T.test("guard.is_alive is false for nil and destroyed units", function()
	local OIH = fresh()
	T.falsy(OIH.guard.is_alive(nil), "nil is not alive")
	T.falsy(OIH.guard.is_alive({ _alive = false }), "destroyed unit is not alive")
	T.truthy(OIH.guard.is_alive({ _alive = true }), "live unit is alive")
end)

T.test("guard.is_alive is false when the engine global is absent", function()
	local OIH = fresh()
	local saved = _G.alive
	_G.alive = nil
	local result = OIH.guard.is_alive({ _alive = true })
	_G.alive = saved
	T.falsy(result, "without alive() the safe answer is 'not alive'")
end)

T.test("guard.ext returns an extension and nil for a missing one", function()
	local OIH = fresh()
	local unit = mock.unit()
	T.truthy(OIH.guard.ext(unit, "contour"), "contour extension found")
	T.eq(OIH.guard.ext(unit, "does_not_exist"), nil, "missing extension is nil")
	T.eq(OIH.guard.ext(nil, "contour"), nil, "nil unit is nil")
end)

T.test("guard.ext contains an accessor that raises", function()
	local OIH = fresh()
	local unit = { _alive = true, contour = function() error("bad extension") end }
	T.eq(OIH.guard.ext(unit, "contour"), nil, "raising accessor yields nil")
end)

T.test("guard.invoke calls a present method and skips a missing one", function()
	local OIH = fresh()
	local obj = { n = 0 }
	function obj:bump(by) self.n = self.n + by return self.n end
	local ok, result = OIH.guard.invoke(obj, "bump", 4)
	T.truthy(ok, "present method invoked")
	T.eq(result, 4, "result returned")
	local ok2 = OIH.guard.invoke(obj, "absent")
	T.falsy(ok2, "missing method is a soft miss")
	local ok3 = OIH.guard.invoke(nil, "bump")
	T.falsy(ok3, "nil object is a soft miss")
end)

T.test("guard.invoke contains a raising method", function()
	local OIH = fresh()
	local obj = { blow = function() error("nope") end }
	local ok = OIH.guard.invoke(obj, "blow")
	T.falsy(ok, "raising method reported as failure, not propagated")
end)

T.test("guard.manager reads the managers table defensively", function()
	local OIH = fresh()
	_G.managers = { hud = { tag = "hud" } }
	T.eq(OIH.guard.manager("hud").tag, "hud", "existing manager returned")
	T.eq(OIH.guard.manager("nope"), nil, "missing manager is nil")
	_G.managers = nil
	T.eq(OIH.guard.manager("hud"), nil, "absent managers table is nil")
	_G.managers = {}
end)
