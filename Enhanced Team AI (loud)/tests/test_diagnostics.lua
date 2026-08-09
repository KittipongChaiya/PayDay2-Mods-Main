-- diagnostics.lua -- what a player gets when they ask what the crew is doing.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(open)
	mock.install_engine({
		groupai = { whisper_mode = not open, enemy_weapons_hot = open and true or false },
	})
	local ns = mock.fresh()
	for _, m in ipairs({
		"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
		"core/profiles.lua", "core/budget.lua", "core/blackboard.lua",
		"gate.lua", "patch/apply.lua", "patch/interop.lua",
		"world/geometry.lua", "world/roster.lua", "world/threats.lua",
		"analysis/threat_score.lua", "analysis/target_matrix.lua",
		"command/focus_fire.lua", "command/roles.lua", "command/commander.lua",
		"tactics/priority.lua", "tactics/cadence.lua", "tactics/cover.lua",
		"controller.lua",
	}) do mock.load(m) end
	local D = mock.load("diagnostics.lua")
	ns.gate:evaluate(0)
	return D, ns
end

T.test("report returns lines rather than printing blindly", function()
	local D = fresh(true)
	local lines = D.report({ quiet = true })
	T.eq(type(lines), "table")
	T.truthy(#lines > 0)
end)

T.test("report names the mod and its version", function()
	local D, ns = fresh(true)
	local text = table.concat(D.report({ quiet = true }), "\n")
	T.truthy(text:find("Enhanced Team AI", 1, true))
	T.truthy(text:find(tostring(ns.VERSION), 1, true))
end)

T.test("report explains why the mod is doing nothing", function()
	local D = fresh(false)
	local text = table.concat(D.report({ quiet = true }), "\n")
	T.truthy(text:lower():find("stealth"), "the first question a player asks deserves an answer")
end)

T.test("report shows the gate state, the tick count and the budget", function()
	local D = fresh(true)
	local text = table.concat(D.report({ quiet = true }), "\n")
	T.truthy(text:lower():find("gate"))
	T.truthy(text:lower():find("tick"))
	T.truthy(text:lower():find("budget"))
end)

T.test("report writes to the log when not told to be quiet", function()
	local D = fresh(true)
	mock.clear_log()
	D.report()
	T.truthy(#mock.log_lines() > 0)
end)

T.test("selftest passes on a healthy install", function()
	local D = fresh(true)
	local ok, results = D.selftest()
	T.truthy(ok, "a clean load must self-report as clean")
	T.truthy(#results > 0)
end)

T.test("selftest fails when a module is missing", function()
	local D, ns = fresh(true)
	ns.commander = nil
	local ok, results = D.selftest()
	T.falsy(ok)
	local text = table.concat((function()
		local t = {}
		for i, r in ipairs(results) do t[i] = r.name .. ":" .. tostring(r.ok) end
		return t
	end)(), ",")
	T.truthy(text:find("commander", 1, true))
end)

T.test("selftest reports the loud gate as a checked invariant", function()
	local D = fresh(false)
	local _, results = D.selftest()
	local found
	for _, r in ipairs(results) do
		if r.name:lower():find("gate") then found = true end
	end
	T.truthy(found, "the mod's defining constraint should be visible in its own health check")
end)

T.test("report survives being called with nothing initialised", function()
	local D, ns = fresh(true)
	ns.controller = nil
	ns.budget = nil
	T.truthy(pcall(D.report, { quiet = true }), "a diagnostic that crashes is worse than none")
end)
