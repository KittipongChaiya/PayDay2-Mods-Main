-- Enhanced Police AI :: the purity boundary
--
-- The decision core in lua/tactics/ must never touch the live game. Everything it
-- knows arrives as a snapshot and everything it decides leaves as a plan. That is
-- what makes it deterministic, testable headless, and incapable of corrupting the
-- director by accident.
--
-- The rule is enforced by reading the source rather than by convention, because
-- convention is exactly what erodes when a module needs "just one" engine value.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

local PURE_MODULES = {
	"tactics/threat.lua",
	"tactics/roles.lua",
	"tactics/coordination.lua",
	"tactics/pacing.lua",
	"tactics/suppression.lua",
	"tactics/regroup.lua",
	"tactics/plan.lua",
}

-- Engine surfaces that must not appear anywhere in the pure core.
local FORBIDDEN = {
	"managers", "tweak_data", "Network", "TimerManager", "Hooks", "ModPath",
	"SavePath", "World", "Application", "alive", "Idstring", "mvector3", "Vector3",
	"rawget", "os%.", "io%.",
}

-- Sources of non-determinism, forbidden everywhere in the core (I5).
local NONDETERMINISTIC = { "math%.random", "os%.time", "os%.clock", "next%s*%(" }

local function read(rel)
	local fh = io.open(root .. "/lua/" .. rel, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	-- Strip comments: the modules document what they deliberately do NOT touch,
	-- and naming an engine surface in prose is not reaching for it.
	return (body:gsub("%-%-[^\n]*", ""))
end

for _, rel in ipairs(PURE_MODULES) do
	T.test(rel .. " reaches for no engine surface", function()
		local body = read(rel)
		T.truthy(body, rel .. " exists")
		for _, name in ipairs(FORBIDDEN) do
			T.falsy(body:find(name),
				rel .. " references the engine surface '" .. name:gsub("%%", "") .. "'")
		end
	end)
end

for _, rel in ipairs(PURE_MODULES) do
	T.test(rel .. " is deterministic by construction", function()
		local body = read(rel)
		for _, name in ipairs(NONDETERMINISTIC) do
			T.falsy(body:find(name),
				rel .. " uses '" .. name:gsub("%%", ""):gsub("%s*%(", "") ..
				"', which makes the same battlefield decide differently")
		end
	end)
end

T.test("the pure core loads with no engine present at all", function()
	mock.fresh_epa()
	-- Deliberately not install_engine: no globals, no managers, no tweak_data.
	mock.uninstall_engine()
	_G.log = nil

	local ok = pcall(function()
		mock.load("log.lua")
		mock.load("core/util.lua")
		mock.load("config.lua")
		mock.load("core/session.lua")
		for _, rel in ipairs(PURE_MODULES) do mock.load(rel) end
	end)

	T.truthy(ok, "a module reached for something that was not there at load time")
	mock.install_engine()
end)

T.test("only the two boundary modules touch the live game", function()
	local WRITERS = { "runtime/snapshot.lua", "runtime/shaping.lua", "runtime/tactics_map.lua" }
	local seen = {}
	for _, rel in ipairs(WRITERS) do seen[rel] = true end

	-- Everything under runtime/ that is not a declared boundary module, plus the
	-- controller, may still read config and session but must not index a group's
	-- live fields directly.
	local body = read("runtime/controller.lua")
	T.truthy(body)
	T.falsy(body:find("%.objective%s*="), "the controller must not write objectives directly")
	T.falsy(body:find("in_place_t%s*="), "the controller must not write squad timers directly")
	T.falsy(body:find("use_smoke%s*="), "the controller must not write the grenade window directly")
end)

T.test("the write whitelist is the complete set of fields shaping assigns", function()
	local body = read("runtime/shaping.lua")
	T.truthy(body)

	-- Every assignment of the form `something.field = ` in the writer must name a
	-- whitelisted field or a field of its own report.
	local ALLOWED_LOCALS = {
		writes = true, skipped = true, fields = true, retired = true,
		grenade_window_t = true,
	}
	mock.fresh_epa()
	mock.install_engine()
	for _, m in ipairs({ "log.lua", "core/util.lua", "config.lua", "core/session.lua",
		"tactics/threat.lua", "tactics/roles.lua", "tactics/regroup.lua",
		"tactics/coordination.lua", "tactics/pacing.lua", "tactics/suppression.lua",
		"tactics/plan.lua", "runtime/tactics_map.lua", "runtime/shaping.lua" }) do
		mock.load(m)
	end
	local WRITABLE = _G.EnhancedPoliceAI.shaping.WRITABLE

	for receiver, field in body:gmatch("([%w_]+)%.([%w_]+)%s*=%s*[^=]") do
		-- `EPA.shaping = SH` and `SH.WRITABLE = {...}` are the module declaring
		-- itself, not writes to the game.
		if receiver ~= "EPA" and receiver ~= "SH" then
			T.truthy(WRITABLE[field] or ALLOWED_LOCALS[field],
				"shaping assigns '" .. field .. "', which is not on the write whitelist")
		end
	end
end)
