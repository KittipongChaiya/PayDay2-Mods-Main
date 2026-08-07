-- Auto Loot Bots :: production-mode guarantees
--
-- Two claims this mod makes about its diagnostics layer are the kind that quietly
-- stop being true. This file is what keeps them honest.
--
--   1. "Near-zero overhead when disabled." Measured against a no-op baseline
--      rather than asserted. Not a benchmark -- a regression guard: if someone
--      adds string building or a table allocation ahead of the level gate, the
--      ratio moves and this fails.
--
--   2. "Instrumentation cannot influence control flow." Enforced by reading the
--      source: a log call must be a statement. The moment one appears in an
--      assignment, a return, or a condition, its value can steer the mod -- which
--      is exactly the failure this whole design exists to prevent.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

mock.fresh_alb()
mock.install_engine()
mock.load("logging/core.lua")
mock.load("log.lua")
mock.load("logging/format.lua")
mock.load("logging/sinks.lua")

local ALB = _G.AutoLootBots
local L = ALB.logger

local ITERATIONS = 20000

local function configure(level, ring)
	ALB.settings = ALB.settings or {}
	ALB.settings.log_level = level
	ALB.settings.log_subsystems = ""
	ALB.settings.log_ring = ring and true or false
	ALB.settings.log_ring_size = 64
	ALB.settings.log_to_file = false
	ALB.settings.log_json = false
	L:configure()
	ALB.log_sinks:reconfigure()
end

local function time(fn)
	local t0 = os.clock()
	fn()
	return os.clock() - t0
end

--== overhead ================================================================

T.test("a suppressed log call costs a small multiple of an empty loop", function()
	configure(L.OFF, false)
	local sink = 0
	local baseline = time(function()
		for i = 1, ITERATIONS do sink = sink + i end
	end)
	local instrumented = time(function()
		for i = 1, ITERATIONS do
			sink = sink + i
			L:trace(L.SUB.nav, nil, "bot %d considering bag %d", i, i)
		end
	end)
	-- Generous: this runs on whatever CPU the suite happens to be on, alongside
	-- whatever else the machine is doing. The point is to catch a change of
	-- ORDER -- eager formatting, an allocation per call -- not to measure ns.
	local budget = math.max(baseline * 40, 0.05)
	T.truthy(instrumented < budget, string.format(
		"suppressed logging took %.4fs against a %.4fs baseline (budget %.4fs)",
		instrumented, baseline, budget))
end)

T.test("a suppressed call never formats its arguments", function()
	configure(L.OFF, false)
	local formatted = 0
	local probe = setmetatable({}, {
		__tostring = function() formatted = formatted + 1 return "x" end,
	})
	for _ = 1, 100 do L:trace(L.SUB.nav, nil, "value=%s", probe) end
	T.eq(formatted, 0, "argument formatting must happen only past the gate")
end)

T.test("a suppressed call allocates nothing measurable", function()
	configure(L.OFF, false)
	collectgarbage("collect")
	local before = collectgarbage("count")
	for i = 1, ITERATIONS do L:trace(L.SUB.nav, nil, "bag %d", i) end
	local growth = collectgarbage("count") - before
	T.truthy(growth < 64, string.format(
		"suppressed logging grew the heap by %.1fkb over %d calls", growth, ITERATIONS))
end)

T.test("a call filtered out by subsystem is just as cheap as one filtered by level", function()
	configure(L.TRACE, false)
	ALB.settings.log_subsystems = "jobs"
	L:configure()
	local formatted = 0
	local probe = setmetatable({}, {
		__tostring = function() formatted = formatted + 1 return "x" end,
	})
	for _ = 1, 100 do L:trace(L.SUB.nav, nil, "value=%s", probe) end
	T.eq(formatted, 0, "a subsystem-filtered call must not format either")
end)

--== production posture ======================================================

T.test("production mode leaves no sinks that touch the disk", function()
	configure(L.OFF, false)
	for _, name in ipairs({ "file", "json" }) do
		T.falsy(L:has_sink(name), "sink '" .. name .. "' must not be attached at log_level OFF")
	end
end)

T.test("the flight recorder retains nothing once switched off", function()
	configure(L.INFO, true)
	L:info(L.SUB.nav, nil, "retained")
	T.truthy(#ALB.log_sinks:tail(10) > 0)
	configure(L.INFO, false)
	T.eq(#ALB.log_sinks:tail(10), 0, "disabling the recorder must free what it held")
end)

--== source-level guarantee: logging cannot steer the mod ====================
-- Reading the source is the only way to check this. A runtime test can show that
-- a particular call returned nil; only the source can show that no call site
-- anywhere uses a return value.

-- Every shipped module, derived from init.lua's load list rather than repeated
-- here. A hand-maintained list silently stops covering the code the moment
-- someone adds a file and forgets to add it twice -- which is exactly when a
-- placeholder or a value-reading log call would slip through. `menu.lua` is
-- appended because it is loaded by the BLT hook, not by init.
local ALL_FILES = (function()
	local f = io.open((_G.__ALB_ROOT or ".") .. "/lua/init.lua", "r")
	assert(f, "could not read init.lua to enumerate shipped modules")
	local body = f:read("*a")
	f:close()
	local out = { "init.lua", "menu.lua" }
	for rel in body:gmatch('load_module%("([^"]+)"%)') do out[#out + 1] = rel end
	assert(#out > 40, "only found " .. #out .. " modules; the scan would be vacuous")
	return out
end)()

-- The gameplay modules: everything except the logging layer itself. The "never
-- read a log call's value" rule is about code that could have its behaviour
-- changed by whether logging is on -- the logging layer is allowed to inspect its
-- own state (log.lua's facade returns the level; the tap branches on the gate),
-- and holding it to a rule about its own subject matter would be nonsense.
local SOURCE_FILES = (function()
	local out = {}
	for _, rel in ipairs(ALL_FILES) do
		if rel ~= "log.lua" and not rel:find("^logging/") then out[#out + 1] = rel end
	end
	return out
end)()

local function read_source(rel)
	local f = io.open((_G.__ALB_ROOT or ".") .. "/lua/" .. rel, "r")
	if not f then return nil end
	local body = f:read("*a")
	f:close()
	return body
end

-- Patterns that would mean a log call's value reaches the surrounding logic.
local FORBIDDEN = {
	{ pattern = "=%s*L:%a+%(", what = "assigned from a log call" },
	{ pattern = "=%s*ALB%.logger:%a+%(", what = "assigned from a log call" },
	{ pattern = "return%s+L:%a+%(", what = "returned from a log call" },
	{ pattern = "return%s+ALB%.logger:%a+%(", what = "returned from a log call" },
	{ pattern = "if%s+L:%a+%(", what = "branched on a log call" },
	{ pattern = "if%s+ALB%.logger:%a+%(", what = "branched on a log call" },
	{ pattern = "if%s+ALB%.log:%a+%(", what = "branched on a legacy log call" },
	{ pattern = "=%s*ALB%.log:%a+%(", what = "assigned from a legacy log call" },
}

T.test("no gameplay module uses a log call's value", function()
	local violations = {}
	for _, rel in ipairs(SOURCE_FILES) do
		local body = read_source(rel)
		if body then
			for _, rule in ipairs(FORBIDDEN) do
				local hit = body:match(rule.pattern)
				if hit then
					-- Note this catches `if L:on(...)` too, and deliberately so: a
					-- gameplay module must not branch on the logger AT ALL, because that
					-- makes its control flow depend on a diagnostics setting. The lazy
					-- `fmt, ...` form already avoids the formatting cost, so the guard
					-- buys nothing outside the logging layer -- which is excluded from
					-- this scan and is the only place `on()` is legitimately used.
					violations[#violations + 1] = rel .. ": " .. rule.what .. " (" .. hit .. ")"
				end
			end
		end
	end
	T.eq(#violations, 0, "logging must never influence control flow:\n    " ..
		table.concat(violations, "\n    "))
end)

T.test("the shipped source contains no placeholders or unfinished work", function()
	local offenders = {}
	-- Unlike the control-flow rule above, this one covers EVERY shipped module --
	-- the logging layer included. Nothing ships half-finished.
	for _, rel in ipairs(ALL_FILES) do
		local body = read_source(rel)
		if body then
			for _, marker in ipairs({ "TODO", "FIXME", "XXX", "PLACEHOLDER",
				"not implemented", "unimplemented" }) do
				if body:find(marker, 1, true) then
					offenders[#offenders + 1] = rel .. " contains '" .. marker .. "'"
				end
			end
		end
	end
	T.eq(#offenders, 0, "unfinished work in shipped source:\n    " ..
		table.concat(offenders, "\n    "))
end)

T.test("every diagnostics module carries a header explaining why it exists", function()
	local bare = {}
	for _, rel in ipairs({ "logging/core.lua", "logging/format.lua", "logging/sinks.lua",
		"logging/context.lua", "logging/tap.lua", "logging/metrics.lua",
		"logging/invariants.lua", "logging/watchdog.lua", "logging/commands.lua" }) do
		local body = read_source(rel)
		if not body then
			bare[#bare + 1] = rel .. " is missing"
		elseif not body:find("^%-%- Auto Loot Bots :: ") then
			bare[#bare + 1] = rel .. " has no module header"
		end
	end
	T.eq(#bare, 0, table.concat(bare, ", "))
end)
