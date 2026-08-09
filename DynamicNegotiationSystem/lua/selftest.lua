-- Dynamic Negotiation System :: in-game invariant check
--
-- Run `DynamicNegotiation.selftest()` from the BLT console during a heist. It
-- reports the live negotiation value, what the levers would do with it, and -- the
-- part that actually matters -- whether the mod is holding any override it should
-- have handed back. A leaked override is the one failure mode that is invisible
-- from inside the game, so this is how it is looked for.
--
-- Read-only: it changes nothing and can be run at any time.

local DNS = _G.DynamicNegotiation
local U = DNS.util

function DNS.selftest()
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

	say("Dynamic Negotiation System v%s", tostring(DNS.VERSION))

	-- Every module the mod needs must be present; a load failure is otherwise silent.
	for _, name in ipairs({
		"util", "config", "session", "capabilities", "weights", "value", "policy",
		"snapshot", "lever_anticipation", "lever_force", "lever_control_window",
		"lever_trade", "controller", "hooks",
	}) do
		if DNS[name] == nil then problem("module '%s' failed to load", name) end
	end

	local CT = DNS.controller
	if not CT then
		say("controller unavailable; nothing further to report")
		return report
	end

	-- pcall rather than util.try: decide() returns three values and try() only
	-- carries the first. decide() is itself fully guarded, so this cannot raise --
	-- but the selftest is the last thing that should ever be the crash.
	local ok_decide, decision, snapshot, cfg = pcall(CT.decide)
	if not ok_decide or type(decision) ~= "table" or type(cfg) ~= "table" then
		problem("the decision pass raised; the mod is running as vanilla")
		return report
	end

	local active = CT.active(snapshot, cfg)
	say("state: %s", active and "negotiating" or "standing down (vanilla)")
	if not active then
		local reasons = {}
		if not cfg.enabled then reasons[#reasons + 1] = "disabled in options" end
		if snapshot.inert then reasons[#reasons + 1] = "client, skirmish or unknown GroupAI state" end
		if snapshot.whisper then reasons[#reasons + 1] = "stealth" end
		if snapshot.hunt then reasons[#reasons + 1] = "hunt mode" end
		if snapshot.assault_disabled then reasons[#reasons + 1] = "mission script owns the assault" end
		say("  reason: %s", #reasons > 0 and table.concat(reasons, ", ") or "no hostages held")
	end

	say("hostages: %d civilian, %d police, %d converted",
		snapshot.counts.civilian, snapshot.counts.police, snapshot.counts.converted)
	say("custody: %d of %d   assault #%d   downs %d   drama %s   difficulty %.2f",
		snapshot.custody, snapshot.crew_size, snapshot.assault_number,
		snapshot.downs, tostring(snapshot.drama_zone), snapshot.difficulty)

	local leverage = DNS.value.evaluate(snapshot, cfg)
	say("leverage: %.3f  (spent %.3f, budget used %.0fs of %.0fs)",
		leverage, snapshot.spent, DNS.session.total_extra_s, cfg.max_total_extra_s)
	say("levers: +%.1fs stand-off, +%.1fs control, force x%.2f, trade under fire %s",
		decision.anticipation_bonus_s, decision.control_bonus_s, decision.force_mul,
		decision.trade_engage and "on" or "off")

	-- The invariant worth checking: outside an assault the mod must be holding
	-- nothing at all. An override still claimed here means a restore path was missed.
	local state = DNS.snapshot.env().state
	local assault_active = U.get(state, "_task_data", "assault", "active") and true or false
	say("assault active: %s", tostring(assault_active))

	if DNS.session.is_owned("hesitation") then
		problem("the hesitation override is still held (it must be released before this call returns)")
	end
	if DNS.session.is_owned("trade") and not assault_active then
		problem("the trade countdown is still held outside an assault")
	end

	local probe = DNS.capabilities.probe(_G)
	local available = {}
	for name, on in pairs(probe.levers) do
		available[#available + 1] = string.format("%s=%s", name, on and "yes" or "NO")
	end
	table.sort(available)
	say("capabilities: %s", table.concat(available, " "))
	if not DNS.hooks._installed then problem("hooks were never installed") end

	for _, line in ipairs(report.lines) do log("[DNS] " .. line) end
	if report.ok then
		log("[DNS] selftest: OK")
	else
		for _, p in ipairs(report.problems) do log("[DNS] selftest PROBLEM: " .. p) end
	end
	return report
end
