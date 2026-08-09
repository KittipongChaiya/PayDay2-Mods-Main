-- Civilian Intelligence :: load smoke
--
-- The unit suites load modules one at a time, in whatever order they need. This one
-- checks the thing they cannot: that the mod loads as a whole, in the order
-- init.lua declares, with nothing present but engine stand-ins -- which is the
-- situation on a real machine at heist start.
--
-- It also enforces the two structural promises: exactly one global, and an init
-- list that matches the modules actually on disk in both directions.

local T = _G.__CI_T
local mock = _G.__CI_mock
local root = _G.__CI_ROOT or "."

local function read(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then error("cannot read " .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

-- The module list init.lua actually loads, in declared order.
local function declared_modules()
	local list = {}
	for rel in read("lua/init.lua"):gmatch('load_module%("([^"]+)"%)') do
		list[#list + 1] = rel
	end
	return list
end

-- Every .lua under lua/, relative to lua/, discovered from disk rather than listed.
-- Uses the directory listing the platform offers; falls back to the declared list
-- when neither is available, in which case the cross-check below is vacuous but the
-- suite still runs.
local function modules_on_disk()
	local found, ok = {}, false
	local pipe = io.popen and io.popen('cd "' .. root .. '/lua" && dir /b /s *.lua 2>nul || find . -name "*.lua"')
	if pipe then
		for line in pipe:lines() do
			ok = true
			local rel = line:gsub("\\", "/"):match("lua/(.+%.lua)$") or line:match("^%./(.+%.lua)$")
			if rel then found[#found + 1] = rel end
		end
		pipe:close()
	end
	if not ok then return nil end
	return found
end

--============================================================================

T.test("every module parses", function()
	for _, rel in ipairs(declared_modules()) do
		local chunk, err = loadfile(root .. "/lua/" .. rel)
		T.truthy(chunk, rel .. " does not parse: " .. tostring(err))
	end
end)

T.test("init.lua loads every module on disk, and every module it loads exists", function()
	local declared = declared_modules()
	T.gte(#declared, 5, "init.lua should be loading a real module list")

	local declared_set = {}
	for _, rel in ipairs(declared) do
		declared_set[rel] = true
		local fh = io.open(root .. "/lua/" .. rel, "r")
		T.truthy(fh, "init.lua loads '" .. rel .. "', which does not exist")
		if fh then fh:close() end
	end

	local disk = modules_on_disk()
	if disk then
		-- Entry points are loaded by BLT from mod.txt, not by init.lua.
		local ENTRY = {
			["init.lua"] = true, ["boot.lua"] = true, ["menu.lua"] = true,
			["attach_civilian.lua"] = true, ["attach_cop.lua"] = true,
		}
		for _, rel in ipairs(disk) do
			if not ENTRY[rel] then
				T.truthy(declared_set[rel],
					"lua/" .. rel .. " exists but init.lua never loads it -- it would be dead code")
			end
		end
	end
end)

T.test("the whole mod loads in declared order with only engine stand-ins present", function()
	mock.install_engine()
	_G.CivilianIntelligence = nil
	_G.ModPath = root .. "/"

	local ok, err = pcall(dofile, root .. "/lua/init.lua")
	T.truthy(ok, "init.lua raised: " .. tostring(err))

	local CI = _G.CivilianIntelligence
	T.truthy(type(CI) == "table", "the namespace exists")
	T.truthy(CI._loaded, "and reports itself loaded")
end)

T.test("a fully loaded mod exposes its public surface", function()
	local CI = _G.CivilianIntelligence
	for _, name in ipairs({ "log", "util", "rng", "config", "profiles", "capabilities" }) do
		T.neq(CI[name], nil, "CI." .. name .. " is missing after a full load")
	end
	T.eq(type(CI.VERSION), "string", "the version is exposed for diagnostics")
end)

T.test("no module reported a load failure", function()
	-- init.lua deliberately survives a broken module rather than taking the game
	-- with it, which means a failure is only visible in the log.
	for _, line in ipairs(mock.log_lines()) do
		T.falsy(line:find("FATAL", 1, true), "a module failed to load: " .. line)
	end
end)

T.test("the mod claims exactly one global", function()
	-- Global pollution is how two mods break each other. The whole mod lives under
	-- one table; the only other names touched are engine globals it must read.
	local before = {}
	for k in pairs(_G) do before[k] = true end

	_G.CivilianIntelligence = nil
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")

	local added = {}
	for k in pairs(_G) do
		if not before[k] and k ~= "CivilianIntelligence" then added[#added + 1] = tostring(k) end
	end
	T.eq(#added, 0, "the mod added extra globals: " .. table.concat(added, ", "))
end)

T.test("loading twice is harmless -- both entry points call init", function()
	-- boot.lua and menu.lua each dofile init.lua, and either may run first.
	local CI = _G.CivilianIntelligence
	local version_before = CI.VERSION
	local config_before = CI.config

	_G.ModPath = root .. "/"
	local ok = pcall(dofile, root .. "/lua/init.lua")
	T.truthy(ok, "a second load must not raise")
	T.eq(_G.CivilianIntelligence.VERSION, version_before, "the namespace is not rebuilt")
	T.eq(_G.CivilianIntelligence.config, config_before, "and settings are not reset")
end)

T.test("the in-game selftest runs against a bare namespace without throwing", function()
	-- It exists to be run when something is wrong, which is exactly when the mod is
	-- least likely to be in a state it expects.
	mock.install_engine()
	_G.CivilianIntelligence = nil
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")

	local ok, report = pcall(_G.CivilianIntelligence.selftest)
	T.truthy(ok, "selftest raised: " .. tostring(report))
	T.eq(type(report), "table", "it returns a report")
	T.eq(type(report.ok), "boolean", "with a verdict")
	T.gt(#report.lines, 0, "and something to say")
end)

T.test("the selftest catches an unfair configuration", function()
	-- The headless suite proves the invariants against every input it can imagine.
	-- The selftest's job is the ones it cannot: a hand-edited settings file, or
	-- another mod writing through config. So it must actually be able to fail.
	local CI = _G.CivilianIntelligence
	local saved = CI.decide.decide
	CI.decide.decide = function()
		return { react_delay_s = -5, report_delay_s = -5, evac_shift_s = 0,
		         compliance_mul = 0.001, hide_bias = 0.5 }
	end
	local report = CI.selftest()
	CI.decide.decide = saved

	T.falsy(report.ok, "an unfair decision must be reported as a problem")
	T.gt(#report.problems, 0, "with the violations listed")
end)

T.test("the civilian debug dump is read-only and survives an unknown key", function()
	local CI = _G.CivilianIntelligence
	T.eq(type(CI.debug_civilian()), "table", "with no argument it lists what is held")
	T.eq(CI.debug_civilian("no_such_civilian"), nil, "an unknown civilian yields nothing")
end)

T.test("each BLT entry point runs against a bare game without raising", function()
	for _, entry in ipairs({ "boot.lua", "menu.lua", "attach_civilian.lua", "attach_cop.lua" }) do
		local fh = io.open(root .. "/lua/" .. entry, "r")
		if fh then
			fh:close()
			mock.install_engine()
			_G.CivilianIntelligence = nil
			_G.ModPath = root .. "/"
			local ok, err = pcall(dofile, root .. "/lua/" .. entry)
			T.truthy(ok, entry .. " raised against a bare game: " .. tostring(err))
		end
	end
end)
