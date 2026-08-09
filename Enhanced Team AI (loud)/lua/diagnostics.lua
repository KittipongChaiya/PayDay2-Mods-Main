-- Enhanced Team AI (loud) :: diagnostics
--
-- Two entry points, both callable from the in-game console:
--
--   EnhancedTeamAILoud.report()    what the crew has been told to do, and if
--                                  nothing, exactly why not
--   EnhancedTeamAILoud.selftest()  is this install intact
--
-- The first question a player asks about a mod that gates itself is "is it even
-- running?". Answering that with "no, because stealth is still live" is the
-- difference between a bug report and a shrug, so the gate's reason string is
-- carried all the way through to here.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log

local D = {}

local function emit(lines, quiet)
	if quiet then return lines end
	for _, line in ipairs(lines) do
		if _G.log then _G.log(line) end
	end
	return lines
end

function D.report(opts)
	opts = opts or {}
	local lines = {}
	local function add(fmt, ...)
		local ok, text = pcall(string.format, fmt, ...)
		lines[#lines + 1] = ok and text or fmt
	end

	add("[Enhanced Team AI (loud)] version %s", tostring(ETAL.VERSION))

	local gate = ETAL.gate
	if gate then
		add("  gate: %s (%s)", gate:is_open() and "OPEN" or "shut", tostring(gate:reason()))
	else
		add("  gate: not loaded")
	end

	local controller = ETAL.controller
	if controller then
		local r = controller:report()
		add("  ticks: %d   bots: %d   threats: %d   focus: %s",
			r.ticks or 0, r.bots or 0, r.threats or 0, tostring(r.focus))
		add("  patched: %s   seams failed: %d",
			tostring(r.patched), ETAL.patch and ETAL.patch:failed_count() or 0)
	else
		add("  ticks: controller not loaded")
	end

	local budget = ETAL.budget
	if budget then
		local b = budget:report()
		add("  budget: %.3f ms/tick, shed level %d%s", b.mean_ms or 0, b.level or 0,
			b.detached and " (DETACHED)" or "")
	else
		add("  budget: not loaded")
	end

	local config = ETAL.config
	if config then
		add("  profile: %s", tostring(config:get("profile")))
		local off = {}
		for _, key in ipairs(config:keys_in_category("behaviour")) do
			if not config:get(key) then off[#off + 1] = key end
		end
		add("  behaviours off: %s", #off > 0 and table.concat(off, ", ") or "none")
	end

	local interop = ETAL.interop
	if interop and interop.registered() then
		add("  interop: registered as a combat provider for Auto Loot Bots")
	end

	local crew = ETAL.blackboard and ETAL.blackboard:crew(nil)
	if crew then
		add("  crew focus: %s across %d bot(s)", tostring(crew.focus_key), crew.bot_count or 0)
	end

	if ETAL.blackboard then
		for _, key in ipairs(ETAL.blackboard:keys()) do
			local advice = ETAL.blackboard:advice(key, nil)
			if advice then
				add("    %s -> %s (%s, cover %.2f)",
					tostring(key), tostring(advice.focus_key), tostring(advice.role),
					advice.cover_bias or 0)
			end
		end
	end

	return emit(lines, opts.quiet)
end

-- Every module the mod needs, plus the invariants worth re-checking at runtime.
local REQUIRED = {
	"util", "log", "events", "config", "profiles", "budget", "blackboard",
	"gate", "patch", "geometry", "roster", "threats", "threat_score",
	"target_matrix", "focus_fire", "roles", "commander",
	"priority", "cadence", "cover", "controller",
}

function D.selftest()
	local results, all_ok = {}, true

	for _, name in ipairs(REQUIRED) do
		local ok = ETAL[name] ~= nil
		results[#results + 1] = { name = "module." .. name, ok = ok }
		if not ok then all_ok = false end
	end

	local gate = ETAL.gate
	results[#results + 1] = {
		name = "gate.reports_a_reason",
		ok = gate ~= nil and type(gate:reason()) == "string",
	}

	-- The gate must be shut whenever we are not the host, whatever else is true.
	local host_ok = true
	if gate and _G.Network and not Network:is_server() and gate:is_open() then
		host_ok = false
	end
	results[#results + 1] = { name = "gate.host_only", ok = host_ok }
	if not host_ok then all_ok = false end

	-- Nothing may be installed before the first alarm.
	local patch = ETAL.patch
	local install_ok = true
	if patch and patch:installed() and gate and not gate:has_ever_opened() then
		install_ok = false
	end
	results[#results + 1] = { name = "gate.no_install_before_alarm", ok = install_ok }
	if not install_ok then all_ok = false end

	for _, r in ipairs(results) do
		if not r.ok then all_ok = false end
	end

	if L then
		L:info(L.SUB.boot, "selftest: %s", all_ok and "ok" or "FAILED")
	end

	return all_ok, results
end

if ETAL then
	ETAL.diagnostics = D
	ETAL.report = D.report
	ETAL.selftest = D.selftest
end

return D
