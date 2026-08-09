-- Civilian Intelligence :: in-game invariant check
--
-- Run `CivilianIntelligence.selftest()` from the BLT console during a heist. It
-- reports what the mod loaded, what it hooked, how many civilians it is currently
-- thinking about -- and, the part that actually matters, whether the fairness
-- invariants still hold against the LIVE settings.
--
-- The headless suite proves those invariants against every input it can imagine. It
-- cannot prove them against a settings file the player edited by hand, a profile
-- another mod applied, or a game build whose reaction constants differ. This can.
--
-- Read-only: it changes nothing and can be run at any time.

local CI = _G.CivilianIntelligence
local U = CI.util

function CI.selftest()
	local report = { ok = true, problems = {}, lines = {} }

	local function say(fmt, ...)
		local ok, line = pcall(string.format, fmt, ...)
		report.lines[#report.lines + 1] = ok and line or tostring(fmt)
	end

	local function problem(fmt, ...)
		report.ok = false
		local ok, line = pcall(string.format, fmt, ...)
		report.problems[#report.problems + 1] = ok and line or tostring(fmt)
	end

	say("Civilian Intelligence v%s", tostring(CI.VERSION))

	-- Every module must be present; init.lua survives a load failure deliberately,
	-- which means a missing module is otherwise visible only in the log.
	for _, name in ipairs({
		"util", "rng", "config", "profiles", "capabilities", "budget",
		"memory", "persona", "appraisal", "decide",
		"percept", "registry", "actuator", "controller", "hooks",
	}) do
		if CI[name] == nil then problem("module '%s' failed to load", name) end
	end

	local CT = CI.controller
	if not CT then
		say("controller unavailable; the mod is running as vanilla")
		return report
	end

	local cfg = CI.config.snapshot()
	say("profile '%s', %s", tostring(CI.profiles.name_of(cfg.profile)),
		cfg.enabled and "enabled" or "DISABLED (vanilla behaviour)")
	say("variation %.2f, memory half-life %.0fs, certainty to act %.2f",
		cfg.variation, cfg.half_life_s, cfg.report_threshold)

	--========================================================================
	-- what actually got hooked
	--========================================================================
	local installed, missing = {}, {}
	local hooks_present = rawget(_G, "Hooks") ~= nil
	for _, id in ipairs(CI.hooks.IDS) do
		-- BLT offers no way to query its own registry, so the mod's own flags are
		-- the honest answer about what it believes it installed.
		-- An `and/or` chain cannot express this: when _lifecycle is false the first
		-- conjunct yields false and the chain falls through to _civilian, so missing
		-- lifecycle hooks were reported as installed -- the exact failure (no
		-- per-heist reseed, no reset between heists) the check exists to surface.
		local group
		if id:find("Sim", 1, true) then
			group = CI.hooks._lifecycle
		else
			group = CI.hooks._civilian
		end
		if group then installed[#installed + 1] = id else missing[#missing + 1] = id end
	end
	say("hooks: %d installed, %d not", #installed, #missing)
	if #missing > 0 then say("  not installed: %s", table.concat(missing, ", ")) end
	if hooks_present and #installed == 0 then
		problem("no hooks installed -- civilians are behaving exactly as vanilla")
	end

	--========================================================================
	-- live state
	--========================================================================
	say("tracking %d civilians, %d personalities held",
		CI.registry.count(), CI.persona.count())
	say("frame budget %d, overruns so far: %d", CI.budget.limit(), CI.budget.overruns())
	if CI.budget.overruns() > 50 then
		say("  the budget is being hit often; consider raising it")
	end
	say("scared-reaction threshold read from the engine: %d", CI.percept.react_scared())

	--========================================================================
	-- the fairness invariants, against the LIVE settings
	--========================================================================
	local worst_react, worst_report, lowest_compliance = 0, 0, math.huge
	local shift_sum, samples = 0, 0

	for confidence = 0, 1, 0.1 do
		for fear = 0, 1, 0.5 do
			for _, resolve in ipairs({ -1, -0.5, 0, 0.5, 1 }) do
				local persona = {
					nerve = resolve, compliance = -1, initiative = 1,
					sociability = 0, resolve = resolve,
				}
				local ok, intent = pcall(CI.decide.decide,
					{ confidence = confidence, fear = fear }, persona, cfg)
				if not ok or type(intent) ~= "table" then
					problem("the decision pass raised; the mod is running as vanilla")
					return report
				end

				if intent.react_delay_s < 0 then
					problem("I2 VIOLATED: a civilian would panic %.2fs SOONER than vanilla",
						-intent.react_delay_s)
				end
				if intent.report_delay_s < 0 then
					problem("I1 VIOLATED: a civilian would report %.2fs SOONER than vanilla",
						-intent.report_delay_s)
				end
				if intent.compliance_mul < 1 / cfg.max_shouts_to_comply - 1e-6 then
					problem("I6 VIOLATED: a civilian could resist more than %d shouts",
						cfg.max_shouts_to_comply)
				end

				worst_react = math.max(worst_react, intent.react_delay_s)
				worst_report = math.max(worst_report, intent.report_delay_s)
				lowest_compliance = math.min(lowest_compliance, intent.compliance_mul)
				shift_sum = shift_sum + intent.evac_shift_s
				samples = samples + 1
			end
		end
	end

	say("worst-case hesitation: %.2fs to panic, %.2fs to report", worst_react, worst_report)
	say("weakest compliance: %.2f (needs %.1f shouts, cap is %d)",
		lowest_compliance, 1 / math.max(lowest_compliance, 1e-6), cfg.max_shouts_to_comply)

	-- The evacuation shift is meant to be symmetric. This sample is deliberately
	-- symmetric in `resolve`, so a non-zero mean here means the lever has acquired a
	-- bias -- which would be a balance change wearing a personality costume.
	local mean_shift = samples > 0 and shift_sum / samples or 0
	if math.abs(mean_shift) > 1e-6 then
		problem("evacuation timing is biased by %.3fs; it must average to zero", mean_shift)
	end

	--========================================================================
	local is_host = U.call(rawget(_G, "Network"), "is_server")
	if is_host == false then
		say("this is a client: the mod is doing no work, as intended")
	end

	if report.ok then
		say("all invariants hold")
	else
		say("%d PROBLEM(S) FOUND", #report.problems)
	end

	-- Written straight to the engine sink rather than through the leveled logger.
	-- The logger is off by default (log_level 0) and ERROR is severity 1, so every
	-- line of this report was being dropped -- a player following the README saw a
	-- returned table and nothing else. A diagnostic the player explicitly asked for
	-- is not log noise, so it does not obey the log level.
	local sink = rawget(_G, "log")
	if type(sink) == "function" then
		for _, line in ipairs(report.lines) do pcall(sink, "[CI] " .. line) end
		for _, line in ipairs(report.problems) do pcall(sink, "[CI]   !! " .. line) end
	end

	return report
end

-- A read-only dump of one civilian's current state. Takes the unit key as shown in
-- the registry; with no argument it lists the keys it is holding.
function CI.debug_civilian(key)
	if key == nil then return CI.registry.keys() end

	local entry = CI.registry.get(key)
	if not entry then return nil end

	local cfg = CI.config.snapshot()
	local t = CI.controller.now()
	return {
		memory = CI.memory.snapshot(entry.mem, t, cfg.half_life_s),
		threat_age = CI.memory.threat_age(entry.mem, t),
		persona = CI.persona.for_key(key, cfg.variation),
		appraisal = entry.last_appraisal,
	}
end
