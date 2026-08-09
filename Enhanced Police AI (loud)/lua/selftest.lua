-- Enhanced Police AI :: in-game self test
--
-- Run EnhancedPoliceAI.selftest() from the console at any point in a heist. It
-- answers the two questions a user actually has -- "is this thing running?" and
-- "if not, why not?" -- and checks the invariants that can be verified live.
--
-- It is read-only. Nothing here writes to the game or to the mod's state, so it is
-- safe to call mid-assault.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local ST = {}
EPA.selftest_module = ST

local function group_ai_state()
	local groupai = U.get(rawget(_G, "managers"), "groupai")
	return U.call(groupai, "state")
end

-- Every global the mod is allowed to have claimed.
local function stray_globals()
	local stray = {}
	for _, name in ipairs({ "EPA", "util", "snapshot", "shaping", "controller", "tactics_map" }) do
		if rawget(_G, name) ~= nil then stray[#stray + 1] = name end
	end
	return stray
end

function ST.run()
	local S = EPA.session
	local report = {
		version = EPA.VERSION,
		modules_loaded = EPA._load_count,
		modules_failed = EPA._load_failures,
		hooks_installed = EPA.hooks._installed == true,
		enabled = EPA.config.get("enabled"),
		preset = EPA.config.get("preset"),
		active = S.active == true,
		reason = S.gate_reason,
		assault = S.assault_number,
		cycle = S.cycle,
		units_edited = EPA.tactics_map.edited_count(S),
		stray_globals = stray_globals(),
		fused = {},
		problems = {},
	}

	for name, blown in pairs(S.fused) do
		if blown then report.fused[#report.fused + 1] = name end
	end

	-- The live gate, evaluated without changing anything: gate() records its
	-- result on the session, so the current values are saved and put back.
	local state = group_ai_state()
	if state then
		local was_active, was_reason = S.active, S.gate_reason
		local open, reason = EPA.controller.gate(state)
		S.active, S.gate_reason = was_active, was_reason
		report.gate_open = open
		report.gate_reason = reason
	else
		report.gate_reason = "no AI director (not in a heist)"
	end

	-- Invariants that can be checked from here.
	if #report.stray_globals > 0 then
		report.problems[#report.problems + 1] =
			"global pollution: " .. table.concat(report.stray_globals, ", ")
	end
	if report.modules_failed > 0 then
		report.problems[#report.problems + 1] =
			report.modules_failed .. " module(s) failed to load: " ..
			table.concat(EPA._load_failed_names or {}, ", ")
	end
	if #report.fused > 0 then
		report.problems[#report.problems + 1] =
			"disabled after faults: " .. table.concat(report.fused, ", ")
	end
	if not report.active and report.units_edited > 0 then
		report.problems[#report.problems + 1] =
			report.units_edited .. " unit(s) still carry mod edits while dormant"
	end

	report.ok = #report.problems == 0
	return report
end

function ST.format(report)
	local lines = {
		string.format("Enhanced Police AI v%s -- %s", report.version,
			report.ok and "OK" or "PROBLEMS FOUND"),
		string.format("  modules   : %d loaded, %d failed", report.modules_loaded, report.modules_failed),
		string.format("  hooks     : %s", report.hooks_installed and "installed" or "NOT installed"),
		string.format("  settings  : %s, preset %s",
			report.enabled and "enabled" or "DISABLED", tostring(report.preset)),
		string.format("  state     : %s (%s)",
			report.active and "ACTIVE" or "dormant", tostring(report.gate_reason or report.reason)),
		string.format("  assault   : #%d, cycle %d", report.assault, report.cycle),
		string.format("  edits     : %d unit(s) currently shaped", report.units_edited),
	}
	for _, problem in ipairs(report.problems) do
		lines[#lines + 1] = "  PROBLEM   : " .. problem
	end
	return table.concat(lines, "\n")
end

-- The console entry point: prints and returns the report.
function EPA.selftest()
	local report = ST.run()
	local text = ST.format(report)

	local sink = rawget(_G, "log")
	if type(sink) == "function" then
		for line in (text .. "\n"):gmatch("(.-)\n") do sink(line) end
	end

	return report, text
end

return ST
