-- The balance guarantee, enforced by reading the source.
--
-- The mod's central promise is "better decisions, not better numbers". A bot
-- must not shoot faster, straighter or further than vanilla, must not see what
-- it has not detected, and must not gain an ability it did not have.
--
-- That promise is easy to state and easy to break by accident -- one line
-- touching tweak_data would do it, and it would look like a reasonable change in
-- a diff. So it is a test that reads the whole source.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T
local root = _G.__ETAL_ROOT or "."

local FILES = {
	"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
	"core/profiles.lua", "core/budget.lua", "core/blackboard.lua",
	"gate.lua", "patch/apply.lua", "patch/interop.lua",
	"world/geometry.lua", "world/roster.lua", "world/threats.lua",
	"analysis/threat_score.lua", "analysis/target_matrix.lua",
	"command/focus_fire.lua", "command/roles.lua", "command/commander.lua",
	"tactics/priority.lua", "tactics/cadence.lua", "tactics/cover.lua",
	"controller.lua", "diagnostics.lua", "init.lua", "boot.lua", "menu.lua",
}

-- Source with comments stripped: the prohibitions below are discussed at length
-- in the comments, and matching those would make the test useless.
local function code(rel)
	local fh = io.open(root .. "/lua/" .. rel, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	return (body:gsub("%-%-%[%[.-%]%]", ""):gsub("%-%-[^\n]*", ""))
end

local function each(fn)
	for _, rel in ipairs(FILES) do
		local body = code(rel)
		T.truthy(body, "missing module: " .. rel)
		fn(rel, body)
	end
end

T.test("no module writes to tweak_data", function()
	-- Damage, health, accuracy, spread, detection ranges and reload speeds all
	-- live here, and it is global: changing it would buff the police too.
	each(function(rel, body)
		T.falsy(body:find("tweak_data%s*[%.%[][^=]*=[^=]"), rel .. " assigns into tweak_data")
	end)
end)

T.test("no module touches the shooting action", function()
	-- CopActionShoot owns spread, falloff, focus delay, aim delay and burst
	-- length. Reaching in here is the difference between a tactics mod and an
	-- aimbot, and there is no legitimate reason for this mod to do it.
	each(function(rel, body)
		for _, name in ipairs({ "CopActionShoot", "_spread", "_falloff", "focus_delay", "aim_delay", "autofire_rounds" }) do
			T.falsy(body:find(name, 1, true), rel .. " touches " .. name)
		end
	end)
end)

T.test("no module raycasts or reads world visibility for itself", function()
	-- Perception is the engine's job. The mod reads what the bots have already
	-- detected and never asks the world a question of its own -- that is the
	-- line between coordination and a wallhack.
	each(function(rel, body)
		for _, name in ipairs({ "World:raycast", "raycast", "check_visibility", "AI_visibility", "get_mask" }) do
			T.falsy(body:find(name, 1, true), rel .. " performs its own perception: " .. name)
		end
	end)
end)

T.test("no module teleports or moves a unit directly", function()
	each(function(rel, body)
		for _, name in ipairs({ "set_position", "warp", "set_rotation", "set_m_pos", "action_request" }) do
			T.falsy(body:find(name, 1, true), rel .. " moves a unit directly: " .. name)
		end
	end)
end)

T.test("no module sends network traffic", function()
	-- Zero traffic is what makes the mod safe for host/client sync, saves and
	-- achievements: there is nothing to desync and nothing to version.
	each(function(rel, body)
		for _, name in ipairs({ "send_to_peers", "LuaNetworking", "session():send", "sync_", "NetworkHelper" }) do
			T.falsy(body:find(name, 1, true), rel .. " sends network traffic: " .. name)
		end
	end)
end)

T.test("no module touches achievements or statistics", function()
	each(function(rel, body)
		for _, name in ipairs({ "managers.achievment", "award", "statistics" }) do
			T.falsy(body:find(name, 1, true), rel .. " touches " .. name)
		end
	end)
end)

T.test("the only enemy perception source is the bots' own detected set", function()
	local body = code("world/threats.lua")
	T.truthy(body:find("detected_attention_objects", 1, true))
	-- The group AI's enemy registry would give the mod every cop on the map,
	-- detected or not.
	for _, name in ipairs({ "_police", "all_enemies", "_enemies" }) do
		T.falsy(body:find(name, 1, true), "threats.lua reads a global enemy list: " .. name)
	end
end)

T.test("the targeting adapter never raises an engine reaction value", function()
	local body = code("tactics/priority.lua")
	T.falsy(body:find("reaction%s*=%s*AIAttentionObject"),
		"the mod chooses targets; it does not make bots more aggressive than the engine decided")
	T.truthy(body:find("_chk_reaction_to_attention_object", 1, true),
		"the reaction must come from the engine's own reaction_func, which applies " ..
		"the cool and stationary clamps -- not from a raw field on the attention record")
	T.truthy(body:find("_can_move", 1, true),
		"reaction_func needs the stationary flag, or the immobilised-bot clamp is skipped")
end)

T.test("the cover adapter is guarded against running on the police", function()
	local body = code("tactics/cover.lua")
	T.truthy(body:find("is_team_ai", 1, true),
		"CopLogicAttack is shared with the enemy AI and must be guarded")
	T.truthy(body:find("TeamAIBrain", 1, true),
		"the guard must identify a bot by its logic table")
end)

T.test("no module raises, ever", function()
	-- Raising is not an option in this mod, even inside a pcall. SuperBLT reports
	-- an error() during its hook-file load phase as fatal even when the raise was
	-- already caught -- a single error("no group AI state to listen to"), used to
	-- mean "not ready yet", killed the game on the loading screen. Failures are
	-- reported through U.report and returned as values.
	each(function(rel, body)
		-- `logger:error(...)` is a method call, not a raise, so the leading
		-- character class excludes ':' and '.'.
		T.falsy(body:find("[^%w_.:]error%s*%("),
			rel .. " calls error(); return a value and report through U.report instead")
		T.falsy(body:find("[^%w_.:]assert%s*%("),
			rel .. " calls assert(); an assertion is a raise with better manners")
	end)
end)

T.test("no placeholders are left in the source", function()
	each(function(rel, body)
		for _, marker in ipairs({ "TODO", "FIXME", "XXX", "PLACEHOLDER", "NotImplemented" }) do
			T.falsy(body:find(marker, 1, true), rel .. " contains a " .. marker)
		end
	end)
end)

T.test("every configurable behaviour is actually consulted somewhere", function()
	-- A setting that nothing reads is a lie told to the player on the options
	-- page. This catches a behaviour that was declared and never wired up.
	mock.install_engine()
	mock.fresh()
	mock.load("core/util.lua")
	mock.load("core/log.lua")
	mock.load("core/events.lua")
	local C = mock.load("core/config.lua")

	local all = {}
	for _, rel in ipairs(FILES) do all[#all + 1] = code(rel) end
	local source = table.concat(all, "\n")

	for _, key in ipairs(C:keys()) do
		T.truthy(source:find('"' .. key .. '"', 1, true),
			"setting '" .. key .. "' is offered but never read")
	end
end)
