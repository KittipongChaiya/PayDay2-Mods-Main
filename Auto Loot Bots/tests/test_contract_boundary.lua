-- Auto Loot Bots :: architectural boundaries, enforced against the source (v5.7)
--
-- The decoupling in v5.7 is not a behaviour anybody can observe from outside. It
-- is a set of rules about which module may know what, and rules like that decay
-- the first time somebody is in a hurry -- a single `ALB.threat:danger_at(...)`
-- dropped into the scheduler would undo it silently and no runtime test would
-- notice.
--
-- So the rules are checked against the shipped source, in the style of
-- test_log_overhead.lua's placeholder scan. Four of them, each with a reason:
--
--   1. DANGER HAS ONE FRONT DOOR. Only the sensing layer may name the threat and
--      influence maps; everything else asks ALB.danger. Two subsystems that read
--      different maps can disagree about how dangerous the same point is in the
--      same scan, which is exactly the bug the authority was built to end.
--
--   2. SURVIVAL KNOWS NOTHING ABOUT ENEMIES. Nothing under survival/ may
--      enumerate, score or identify an enemy unit. Survival compares a scalar
--      field over candidate points; the moment it can name a target it has become
--      combat decision making with a friendlier filename.
--
--   3. COMBAT CAPABILITIES ARE DECLARED IN ONE PLACE. Only modules under
--      providers/ may register a behaviour that serves a combat capability.
--
--   4. THE PUBLIC SURFACE IS SMALL AND KNOWN. ALB.api exposes exactly the
--      documented functions -- no mutator into jobs, claims, interactions or
--      recovery.
--
-- HONEST LIMITATION, stated here as well as in the docs: Lua has no sandbox. A
-- provider CAN reach into internals regardless of what this file asserts. What
-- ships is a narrow documented surface, this whitelist, and runtime detection for
-- the breaches Auto Loot Bots can observe. That is enforcement by contract and
-- detection, not by confinement, and pretending otherwise would be worse than the
-- limitation itself.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local root = _G.__ALB_ROOT or "."

local function read(rel)
	local f = io.open(root .. "/" .. rel, "r")
	if not f then return nil end
	local body = f:read("*a")
	f:close()
	return (body:gsub("\r", ""))
end

-- Every shipped Lua module, discovered from init.lua rather than from a hard-coded
-- list -- a module nobody loads is not shipped, and a module added without being
-- loaded would silently escape every check below.
local function shipped_modules()
	local body = assert(read("lua/init.lua"), "could not read init.lua")
	local out = {}
	for rel in body:gmatch('load_module%("([^"]+)"%)') do
		out[#out + 1] = "lua/" .. rel
	end
	return out
end

-- Strip comments so a rule cannot be tripped by a module that merely explains
-- itself. Long strings are rare in this codebase and none of them contain code.
local function code_only(body)
	body = body:gsub("%-%-%[%[.-%]%]", "")     -- block comments
	body = body:gsub("%-%-[^\n]*", "")          -- line comments
	return body
end

local function lines_matching(body, pattern)
	local hits = {}
	local n = 0
	for line in body:gmatch("[^\n]*") do
		n = n + 1
		if line:find(pattern) then hits[#hits + 1] = n .. ": " .. line end
	end
	return hits
end

--============================================================================
-- 1. danger has one front door
--============================================================================

-- The sensing layer itself, plus the maps. These BUILD the danger picture; asking
-- them to go through the facade that reads them would be circular.
local DANGER_LAYER = {
	["lua/intel/danger.lua"] = true,
	["lua/intel/influence.lua"] = true,
	["lua/intel/visibility.lua"] = true,
	["lua/managers/threat.lua"] = true,
}

T.test("only the sensing layer reads the danger maps directly", function()
	local offenders = {}
	for _, path in ipairs(shipped_modules()) do
		if not DANGER_LAYER[path] then
			local body = read(path)
			if body then
				local code = code_only(body)
				for _, ref in ipairs({ "ALB%.threat", "ALB%.influence", "ALB%.visibility" }) do
					local hits = lines_matching(code, ref)
					for _, hit in ipairs(hits) do
						offenders[#offenders + 1] = path .. "  " .. hit
					end
				end
			end
		end
	end
	T.eq(#offenders, 0, "these modules reach past ALB.danger:\n    " ..
		table.concat(offenders, "\n    "))
end)

T.test("the danger authority is what everything else actually uses", function()
	-- The mirror of the rule above: if the front door existed but nobody used it,
	-- the check above would pass over a codebase that had simply stopped asking.
	local users = 0
	for _, path in ipairs(shipped_modules()) do
		if not DANGER_LAYER[path] then
			local body = read(path)
			if body and code_only(body):find("ALB%.danger") then users = users + 1 end
		end
	end
	T.truthy(users >= 3, "only " .. users .. " modules use the danger authority")
end)

--============================================================================
-- 2. survival knows nothing about enemies
--============================================================================

T.test("nothing under survival/ can identify, enumerate or score an enemy", function()
	-- Survival compares a scalar field over candidate points. The moment it can
	-- name a target it has become combat decision making with a nicer filename.
	local forbidden = {
		"all_enemies", "enemies", "specials", "_tweak_table",
		"target", "engage", "suppress", "flank", "line_of_fire",
	}
	local offenders = {}
	for _, path in ipairs(shipped_modules()) do
		if path:find("^lua/survival/") then
			local code = code_only(assert(read(path), "could not read " .. path))
			for _, word in ipairs(forbidden) do
				for _, hit in ipairs(lines_matching(code, word)) do
					offenders[#offenders + 1] = path .. "  " .. hit
				end
			end
		end
	end
	T.eq(#offenders, 0, "survival must stay independent of offensive decisions:\n    " ..
		table.concat(offenders, "\n    "))
end)

T.test("survival modules exist and are shipped", function()
	-- Otherwise the check above passes vacuously the day somebody deletes them.
	local found = 0
	for _, path in ipairs(shipped_modules()) do
		if path:find("^lua/survival/") then found = found + 1 end
	end
	T.truthy(found >= 2, "expected the survival package to be loaded, found " .. found)
end)

--============================================================================
-- 3. combat capabilities are declared in one place
--============================================================================

T.test("only providers/ may serve a combat capability", function()
	local ALB = (function()
		mock.fresh_alb(); mock.install_engine()
		mock.load("logging/core.lua"); mock.load("log.lua")
		mock.load("providers/contract.lua")
		return _G.AutoLootBots
	end)()

	local offenders = {}
	for _, path in ipairs(shipped_modules()) do
		if not path:find("^lua/providers/") then
			local code = code_only(read(path) or "")
			for capture in code:gmatch('capability%s*=%s*"([^"]+)"') do
				-- A behaviour outside providers/ may only ever serve something Auto
				-- Loot Bots itself implements -- which is survival, by definition.
				if not ALB.provider_contract.alb_can_serve(capture) then
					offenders[#offenders + 1] = path .. " declares '" .. capture .. "'"
				end
			end
		end
	end
	T.eq(#offenders, 0, "combat capabilities declared outside providers/:\n    " ..
		table.concat(offenders, "\n    "))
end)

T.test("no shipped module reaches for the deprecated ALB.combat shim", function()
	-- The shim is for third-party mods, not for us. New code calls the modules its
	-- contents moved to.
	local offenders = {}
	for _, path in ipairs(shipped_modules()) do
		if path ~= "lua/combat.lua" then
			local code = code_only(read(path) or "")
			for _, hit in ipairs(lines_matching(code, "ALB%.combat%.")) do
				offenders[#offenders + 1] = path .. "  " .. hit
			end
		end
	end
	T.eq(#offenders, 0, "these modules use the deprecated shim:\n    " ..
		table.concat(offenders, "\n    "))
end)

--============================================================================
-- 4. the public surface is small and known
--============================================================================

local EXPECTED_API = {
	-- identity
	version = true,
	-- read
	mission = true, crew = true, bot = true, tasks = true, reservations = true,
	interactions = true, carried = true, resume_point = true,
	danger = true, danger_at = true, sustained_danger_at = true,
	predicted_danger_at = true, advantage_at = true, tension_at = true,
	line_of_sight = true, enemies = true,
	-- control
	request_suspend = true, suspend_crew = true, release_suspend = true,
	release_all_for = true, is_suspended = true, suspension_count = true,
}

T.test("the API exposes exactly the documented functions", function()
	-- A function that appears here without being documented is a surface another
	-- mod will start depending on, and then it cannot be changed.
	mock.fresh_alb(); mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/suspension.lua")
	mock.load("api/state.lua"); mock.load("api/control.lua")
	local API = _G.AutoLootBots.api

	local extra = {}
	for name, value in pairs(API) do
		if type(value) == "function" and not EXPECTED_API[name] then
			-- Leading underscore marks a shared internal, not part of the contract.
			if name:sub(1, 1) ~= "_" then extra[#extra + 1] = name end
		end
	end
	table.sort(extra)
	T.eq(#extra, 0, "undocumented API functions: " .. table.concat(extra, ", "))

	local missing = {}
	for name in pairs(EXPECTED_API) do
		if type(API[name]) ~= "function" then missing[#missing + 1] = name end
	end
	table.sort(missing)
	T.eq(#missing, 0, "documented API functions that do not exist: " ..
		table.concat(missing, ", "))
end)

T.test("the API never touches internals it has no business touching", function()
	-- Read the source rather than the table: a mutator could be added as a local
	-- and exposed indirectly, and this is the check that would still catch it.
	local forbidden = {
		"_finish", "release_bag", "reserve%(", "set_objective",
		"blackboard:release", "blackboard:claim", "jobs:_", "recovery:",
	}
	local offenders = {}
	for _, path in ipairs({ "lua/api/state.lua", "lua/api/control.lua" }) do
		local code = code_only(assert(read(path), "could not read " .. path))
		for _, word in ipairs(forbidden) do
			for _, hit in ipairs(lines_matching(code, word)) do
				offenders[#offenders + 1] = path .. "  " .. hit
			end
		end
	end
	T.eq(#offenders, 0, "the API reaches into internals:\n    " ..
		table.concat(offenders, "\n    "))
end)

--============================================================================
-- the logistics systems stay independent of combat
--============================================================================

T.test("no logistics module knows a provider exists", function()
	-- Logistics, interaction, reservation, recovery, scheduling, human behaviour
	-- and mission planning must all be describable without mentioning combat. The
	-- only permitted coupling is through ALB.suspension, which is a general
	-- "somebody else is driving this bot" mechanism -- revive priority would use it
	-- just as happily.
	local logistics = {
		"lua/jobs.lua", "lua/scheduler.lua", "lua/deposit.lua", "lua/relay.lua",
		"lua/destinations.lua", "lua/priorities.lua",
		"lua/logistics/staging.lua", "lua/logistics/redistribution.lua",
		"lua/managers/task_scheduler.lua", "lua/managers/reservation.lua",
		"lua/managers/recovery.lua", "lua/managers/delivery.lua",
		"lua/managers/interaction.lua", "lua/interaction/fsm.lua",
		"lua/managers/navigation.lua", "lua/managers/mission_analysis.lua",
		"lua/planning/mission_plan.lua", "lua/planning/arbiter.lua",
		"lua/human/gate.lua", "lua/human/persona.lua",
	}
	local forbidden = { "ALB%.combat_ai", "ALB%.combat_bridge",
		"ALB%.provider_", "provider_contract" }
	local offenders = {}
	for _, path in ipairs(logistics) do
		local code = code_only(read(path) or "")
		for _, word in ipairs(forbidden) do
			for _, hit in ipairs(lines_matching(code, word)) do
				offenders[#offenders + 1] = path .. "  " .. hit
			end
		end
	end
	T.eq(#offenders, 0, "logistics modules must not know about combat providers:\n    " ..
		table.concat(offenders, "\n    "))
end)

T.test("the mission planner no longer plans combat", function()
	-- `defend` and `hold_ground` were combat planning. They are gone, and this is
	-- what stops them coming back by way of a well-meaning patch.
	local code = code_only(assert(read("lua/planning/mission_plan.lua")))
	T.falsy(code:find("hold_ground"), "hold_ground is back in the domain")
	T.falsy(code:find('"defend"'), "a defend step is back in the domain")
end)
