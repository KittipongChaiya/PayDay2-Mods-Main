-- Auto Loot Bots :: developer debug commands
--
-- What you run when the bots are misbehaving *right now*. Available two ways:
--
--   SuperBLT console (launch the game with -console):
--       AutoLootBots.dbg:jobs()
--       AutoLootBots.dbg:all()
--   Options menu: Mod Options -> Auto Loot Bots -> Diagnostics -> the dump buttons
--
-- Two design rules, both learned from the fact that a dump is used precisely when
-- something is already broken:
--
--   NEVER THROW. State is half-built, units are dead, managers may be missing.
--   Every accessor here is guarded, and every command returns a string rather than
--   relying on a manager being present.
--
--   ALWAYS SAY SOMETHING. A command that finds nothing prints "none" rather than
--   staying silent -- silence is indistinguishable from a command that failed.
--
-- Output goes through the logger at INFO under the `cmd` subsystem, so it lands in
-- whatever sinks are attached (console, file, JSON) and is captured by the flight
-- recorder like anything else. Uniquely, these commands bypass the level gate:
-- someone reporting a bug is running default settings, and a dump that went silent
-- in production would be useless exactly when it is needed.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.dbg = ALB.dbg or {}
local DBG = ALB.dbg

DBG.NONE = "(none)"

--============================================================================
-- output
--============================================================================
-- Write a dump line. Deliberately NOT gated on the log level -- see the header.
-- Records still carry full structure, so a dump made with the JSON sink on is
-- machine-readable too.
local function emit(fmt, ...)
	local ok, msg = pcall(string.format, fmt, ...)
	if not ok then msg = tostring(fmt) end
	local raw = rawget(_G, "log")
	if L.enabled and L._gate[L.SUB.cmd][L.INFO] then
		L:_dispatch(L.INFO, L.SUB.cmd, nil, "%s", msg)
	elseif raw then
		raw("[Auto Loot Bots] " .. msg)
	end
	return msg
end

-- Emit a titled block. Returns the whole block as one string so a caller can
-- capture it (the menu buttons ignore it; a console user often wants it).
local function block(title, lines)
	local out = { "== " .. title .. " ==" }
	emit("== %s ==", title)
	if #lines == 0 then
		out[#out + 1] = DBG.NONE
		emit("  %s", DBG.NONE)
	else
		for _, line in ipairs(lines) do
			out[#out + 1] = line
			emit("  %s", line)
		end
	end
	return table.concat(out, "\n")
end

-- Read `fn()` without ever letting a half-built manager break a dump.
local function safe(fn, fallback)
	local ok, res = pcall(fn)
	if ok and res ~= nil then return res end
	return fallback
end

local function sorted_keys(t)
	local keys = {}
	for k in pairs(t or {}) do keys[#keys + 1] = tostring(k) end
	table.sort(keys)
	return keys
end

--============================================================================
-- commands
--============================================================================

-- Live loot jobs: who is hauling what, in which phase, for how many attempts.
function DBG:jobs()
	local lines = {}
	local by_bot = safe(function() return ALB.jobs.by_bot end, {})
	for _, bot_key in ipairs(sorted_keys(by_bot)) do
		local job = by_bot[bot_key]
		lines[#lines + 1] = string.format(
			"bot=%s task=%s bag=%s phase=%s attempts=%s dest=%s",
			bot_key, tostring(job.id or "-"), tostring(job.bag_key or "-"),
			tostring(job.phase or "-"), tostring(job.deliver_attempts or 0),
			tostring(job.dest and job.dest.kind or "-"))
	end
	local active = safe(function() return ALB.tasks:active_count() end, 0)
	lines[#lines + 1] = string.format("coordinator task instances: %d", active)
	return block("jobs", lines)
end

-- The bag <-> bot reservation table, with any inconsistency called out rather
-- than printed as if it were fine.
function DBG:reservations()
	local lines = {}
	local A = safe(function() return ALB.assignment end, nil)
	if A then
		for _, bag_key in ipairs(sorted_keys(A.reserved)) do
			lines[#lines + 1] = string.format("bag=%s -> bot=%s", bag_key, tostring(A.reserved[bag_key]))
		end
		for _, bag_key in ipairs(sorted_keys(A.deposit_attempts)) do
			lines[#lines + 1] = string.format("bag=%s deposit attempts=%d",
				bag_key, A.deposit_attempts[bag_key])
		end
	end

	local INV = ALB.log_invariants
	if INV then
		for _, problem in ipairs(safe(function() return INV.check_reservations() end, {})) do
			lines[#lines + 1] = "PROBLEM: " .. problem
		end
	end

	local BB = safe(function() return ALB.blackboard._owner end, nil)
	if BB then
		for _, res in ipairs(sorted_keys(BB)) do
			lines[#lines + 1] = string.format("claim %s -> %s", res, tostring(BB[res]))
		end
	end
	return block("reservations", lines)
end

-- Scheduler configuration and what it last did. The weights are here because a
-- surprising assignment is usually a weight the user forgot they changed.
function DBG:scheduler()
	local s = ALB.settings or {}
	local lines = {
		string.format("mode=%s  defer=%s",
			s.use_optimal_assignment and "optimal(Hungarian)" or "greedy",
			tostring(s.predictive_defer)),
		string.format("weights: value=%s efficiency=%s distance=%s mission=%s escape=%s danger=%s congestion=%s",
			tostring(s.w_value), tostring(s.w_efficiency), tostring(s.w_distance),
			tostring(s.w_mission), tostring(s.w_escape), tostring(s.w_danger),
			tostring(s.w_congestion)),
		string.format("max_looters=%s  max_assign_per_tick=%s",
			tostring(s.max_looters), tostring(ALB.C and ALB.C.max_assign_per_tick)),
	}
	local M = ALB.log_metrics
	if M and M.enabled then
		local sum = M:summary("schedule")
		lines[#lines + 1] = string.format("schedule phase: n=%d p50=%.1fms p95=%.1fms max=%.1fms",
			sum.n, sum.p50, sum.p95, sum.max)
	end
	return block("scheduler", lines)
end

-- Every AI teammate: what we think it is doing and what the game thinks.
function DBG:bots()
	local lines = {}
	local C = ALB.log_context
	local list = safe(function() return ALB.bots.all_bots() end, {})
	for _, bot in ipairs(list) do
		local id = C and C.describe_bot(bot) or "?"
		local state = C and C.describe_ai_state(bot) or "?"
		local job = safe(function() return ALB.jobs.by_bot[bot:key()] end, nil)
		lines[#lines + 1] = string.format("%s state=%s job=%s carrying=%s",
			id, state, tostring(job and job.id or "-"),
			tostring(safe(function() return ALB.bots.is_carrying(bot) end, false)))
	end
	return block("bots", lines)
end

-- Mission state: mode, escape, and the drop-offs currently in play.
function DBG:mission()
	local lines = {}
	local C = ALB.log_context
	lines[#lines + 1] = "state: " .. tostring(C and C:mission() or "-")
	lines[#lines + 1] = "escape: " ..
		tostring(safe(function() return ALB.mission_analysis:escape_state() end, "-"))
	local dests = safe(function() return ALB.controller._dests end, {})
	lines[#lines + 1] = string.format("drop-offs known: %d", #dests)
	for i, d in ipairs(dests) do
		lines[#lines + 1] = string.format("  [%d] kind=%s", i, tostring(d.kind))
	end
	local rejected = safe(function() return ALB.bags.rejection_summary() end, "")
	if rejected ~= "" then
		lines[#lines + 1] = "bags skipped by reason: " .. rejected
	end
	return block("mission", lines)
end

-- Navigation: cache effectiveness and stuck-recovery history.
function DBG:nav()
	local lines = {}
	local M = ALB.log_metrics
	if M and M.enabled then
		lines[#lines + 1] = string.format("nav cache hit rate: %.0f%%", M:hit_rate("nav") * 100)
		lines[#lines + 1] = string.format("route cache hit rate: %.0f%%", M:hit_rate("route") * 100)
	else
		lines[#lines + 1] = "cache metrics are off (enable log_metrics for hit rates)"
	end
	lines[#lines + 1] = string.format("stuck recoveries this session: %s",
		tostring(safe(function() return ALB.navigation:stuck_recoveries() end, 0)))
	return block("navigation", lines)
end

-- Performance: profiler summary, metric series and heap size.
function DBG:perf()
	local lines = {}
	local M = ALB.log_metrics
	if M then
		lines[#lines + 1] = M:report()
		if not M.enabled then
			lines[#lines + 1] = "(metrics are off -- enable log_metrics for percentiles)"
		end
	end
	lines[#lines + 1] = string.format("profiler: %s",
		(ALB.settings and ALB.settings.enable_profiler) and "on" or "off")
	return block("performance", lines)
end

-- Outstanding derived warnings.
function DBG:watchdog()
	local lines = {}
	local W = ALB.watchdog
	if not W then return block("watchdog", lines) end
	lines[#lines + 1] = "enabled: " .. tostring(W.enabled)
	for _, problem in ipairs(safe(function() return W:active_problems() end, {})) do
		lines[#lines + 1] = problem
	end
	return block("watchdog", lines)
end

-- The diagnostics configuration itself, so a bug report says how it was captured.
function DBG:settings()
	local s = ALB.settings or {}
	local lines = {
		string.format("log_level=%s (%s)", tostring(s.log_level),
			L.LEVEL_NAME[s.log_level] or "OFF"),
		string.format("log_subsystems=%q", tostring(s.log_subsystems)),
		string.format("sinks: %s", table.concat(L:sink_names(), ", ")),
		string.format("log_watchdog=%s  log_metrics=%s  log_ring=%s(%s)",
			tostring(s.log_watchdog), tostring(s.log_metrics),
			tostring(s.log_ring), tostring(s.log_ring_size)),
		string.format("mod version %s", tostring(ALB.VERSION)),
	}
	return block("diagnostics settings", lines)
end

-- Replay the flight recorder: the last `count` records, oldest first.
function DBG:tail(count)
	count = tonumber(count) or 30
	local S = ALB.log_sinks
	if not S then return block("recent records", {}) end
	local records = safe(function() return S:tail(count) end, {})
	if #records == 0 then
		local hint = (ALB.settings and ALB.settings.log_ring)
			and "the flight recorder is empty"
			or "the flight recorder is off (enable log_ring)"
		return block("recent records", { hint })
	end
	local F = ALB.log_format
	local lines = {}
	for _, rec in ipairs(records) do
		lines[#lines + 1] = F and F.text(rec, false) or tostring(rec.msg)
	end
	return block("recent records", lines)
end

-- Everything, in the order you would want it when diagnosing cold.
function DBG:all()
	local parts = {}
	for _, name in ipairs({ "settings", "mission", "bots", "jobs", "reservations",
		"scheduler", "nav", "perf", "watchdog" }) do
		parts[#parts + 1] = safe(function() return DBG[name](DBG) end, "")
	end
	return table.concat(parts, "\n")
end

function DBG:help()
	return block("debug commands", {
		"AutoLootBots.dbg:scheduler()     assignment mode, weights, timing",
		"AutoLootBots.dbg:reservations()  bag<->bot table, claims, inconsistencies",
		"AutoLootBots.dbg:jobs()          live loot jobs and task instances",
		"AutoLootBots.dbg:bots()          every AI teammate and its state",
		"AutoLootBots.dbg:mission()       mode, escape state, drop-offs, skipped bags",
		"AutoLootBots.dbg:nav()           cache hit rates and stuck recoveries",
		"AutoLootBots.dbg:perf()          timings, percentiles, memory",
		"AutoLootBots.dbg:watchdog()      outstanding derived warnings",
		"AutoLootBots.dbg:settings()      how diagnostics are currently configured",
		"AutoLootBots.dbg:tail(n)         replay the last n recorded events",
		"AutoLootBots.dbg:all()           every dump above, in diagnosis order",
	})
end
