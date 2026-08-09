-- The layer DAG, enforced by reading the source.
--
-- The architecture only holds if the arrows point one way. A single upward
-- reference -- an analysis module reaching for the gate, a pure command module
-- calling `managers` -- would be invisible in review and would quietly make the
-- pure layers untestable and the tick unpredictable. So it is a test.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T
local root = _G.__ETAL_ROOT or "."

local function read(rel)
	local fh = io.open(root .. "/lua/" .. rel, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	return body
end

-- Layer number: a file may reference its own layer and anything below it.
local LAYER = {
	["core/util.lua"] = 1, ["core/log.lua"] = 1, ["core/events.lua"] = 1,
	["core/config.lua"] = 1, ["core/profiles.lua"] = 1, ["core/budget.lua"] = 1,
	["core/blackboard.lua"] = 1,
	["world/geometry.lua"] = 2, ["world/roster.lua"] = 2, ["world/threats.lua"] = 2,
	["analysis/threat_score.lua"] = 3, ["analysis/target_matrix.lua"] = 3,
	["command/focus_fire.lua"] = 4, ["command/roles.lua"] = 4, ["command/commander.lua"] = 4,
	["gate.lua"] = 5, ["patch/apply.lua"] = 5, ["patch/interop.lua"] = 5,
	["tactics/priority.lua"] = 6, ["tactics/cadence.lua"] = 6,
	["tactics/cover.lua"] = 6,
	["controller.lua"] = 7, ["diagnostics.lua"] = 7,
}

-- ETAL.<name> -> the layer that name lives in.
local MEMBER_LAYER = {
	util = 1, log = 1, events = 1, config = 1, profiles = 1, budget = 1, blackboard = 1,
	geometry = 2, roster = 2, threats = 2,
	threat_score = 3, target_matrix = 3,
	focus_fire = 4, roles = 4, commander = 4,
	gate = 5, patch = 5, interop = 5,
	priority = 6, cadence = 6, cover = 6,
	controller = 7, diagnostics = 7,
}

local function files()
	local out = {}
	for rel in pairs(LAYER) do out[#out + 1] = rel end
	table.sort(out)
	return out
end

T.test("every module named in the layer map exists", function()
	for _, rel in ipairs(files()) do
		T.truthy(read(rel), "missing module: " .. rel)
	end
end)

T.test("no module references a layer above its own", function()
	for _, rel in ipairs(files()) do
		local body = read(rel)
		local mine = LAYER[rel]
		for member in body:gmatch("ETAL%.(%w+)") do
			local theirs = MEMBER_LAYER[member]
			if theirs then
				T.truthy(theirs <= mine,
					string.format("%s (layer %d) reaches up to ETAL.%s (layer %d)",
						rel, mine, member, theirs))
			end
		end
	end
end)

T.test("the pure layers never touch the engine", function()
	-- analysis, command and geometry must be runnable with no game at all. If
	-- one of them names a manager, it stops being unit-testable and starts being
	-- a source of tick-to-tick variance.
	local FORBIDDEN = { "managers%.", "World:", "TimerManager", "Network[:.]", "mvector3", "Vector3%(" }
	for _, rel in ipairs({
		"world/geometry.lua",
		"analysis/threat_score.lua", "analysis/target_matrix.lua",
		"command/focus_fire.lua", "command/roles.lua", "command/commander.lua",
	}) do
		local body = read(rel):gsub("%-%-[^\n]*", "")
		for _, pattern in ipairs(FORBIDDEN) do
			T.falsy(body:find(pattern), rel .. " reaches into the engine: " .. pattern)
		end
	end
end)

T.test("only patch/apply.lua writes to an engine table", function()
	-- Assignment to a global class member is how a mod patches the game. If it
	-- happens anywhere but the one module that is tested for it, the "installs
	-- nothing during stealth" guarantee is no longer provable.
	local ALLOWED = { ["patch/apply.lua"] = true }
	local ENGINE_CLASSES = {
		"TeamAILogicIdle", "TeamAILogicAssault", "TeamAILogicBase", "TeamAILogicTravel",
		"TeamAILogicDisabled", "TeamAIBrain", "CopLogicAttack", "CopLogicIdle",
		"CopLogicBase", "GroupAIStateBase", "PlayerMovement",
	}
	for _, rel in ipairs(files()) do
		if not ALLOWED[rel] then
			local body = read(rel):gsub("%-%-[^\n]*", "")
			for _, class in ipairs(ENGINE_CLASSES) do
				T.falsy(body:find(class .. "%s*%.%s*[%w_]+%s*="),
					rel .. " assigns to " .. class)
				T.falsy(body:find("function%s+" .. class .. "[:.]"),
					rel .. " defines a method on " .. class)
			end
		end
	end
end)

T.test("nothing declares a global other than the mod's namespace", function()
	for _, rel in ipairs(files()) do
		local body = read(rel):gsub("%-%-[^\n]*", "")
		for name in body:gmatch("\n(%a[%w_]*)%s*=") do
			T.eq(name, "EnhancedTeamAILoud", rel .. " creates the global '" .. name .. "'")
		end
	end
end)

T.test("every module registers itself under the single namespace", function()
	for _, rel in ipairs(files()) do
		local body = read(rel)
		T.truthy(body:find("ETAL%.[%w_]+ = ") or body:find("ETAL%.report") or rel == "patch/apply.lua",
			rel .. " does not publish itself under ETAL")
	end
end)
