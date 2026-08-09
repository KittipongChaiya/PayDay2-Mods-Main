-- Civilian Intelligence :: architectural boundaries
--
-- Several of the mod's promises are architectural claims, and claims rot. These are
-- checked mechanically against the source rather than left to review.
--
-- This file grows with the mod: Phase 1 adds the purity scan over mind/*, Phase 2
-- the "no new information" and "no new alerts" scans. What is here now applies to
-- every module the mod will ever have.

local T = _G.__CI_T
local root = _G.__CI_ROOT or "."

local function source(rel)
	local fh = io.open(root .. "/lua/" .. rel, "r")
	if not fh then error("cannot read lua/" .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

-- Strip comments and string literals before scanning: the modules discuss
-- `math.random` and `managers` in prose constantly, and a comment explaining why
-- something is forbidden must not be mistaken for doing it.
local function code_only(text)
	text = text:gsub("%-%-%[%[.-%]%]", " ")
	text = text:gsub("%-%-[^\n]*", " ")
	text = text:gsub('"[^"\n]*"', '""')
	text = text:gsub("'[^'\n]*'", "''")
	return text
end

-- Every module the mod ships, discovered from init.lua plus the BLT entry points.
-- Discovered rather than listed so a new module is scanned automatically.
local function all_modules()
	local list = { "init.lua" }
	for rel in source("init.lua"):gmatch('load_module%("([^"]+)"%)') do
		list[#list + 1] = rel
	end
	for _, entry in ipairs({ "boot.lua", "menu.lua", "attach_civilian.lua", "attach_cop.lua" }) do
		local fh = io.open(root .. "/lua/" .. entry, "r")
		if fh then
			fh:close()
			list[#list + 1] = entry
		end
	end
	return list
end

local MODULES = all_modules()

T.test("the scan actually covers the mod", function()
	T.gte(#MODULES, 6, "too few modules discovered -- the scan below would be vacuous")
end)

--============================================================================
-- I7 -- determinism
--============================================================================

T.test("nothing anywhere in the mod uses the shared random generator", function()
	-- PAYDAY 2 has ONE global Lua generator, which the game itself draws from.
	-- Taking numbers out of it would shift vanilla's own sequence -- the mod would
	-- perturb behaviour it never touched. core/rng.lua exists to make this possible.
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		T.falsy(body:find("math%.random"), rel .. " calls math.random")
		T.falsy(body:find("%f[%w_]os%.time%f[^%w_]"), rel .. " reads wall-clock time")
		T.falsy(body:find("%f[%w_]os%.clock%f[^%w_]"), rel .. " reads the process clock")
	end
end)

T.test("nothing seeds the shared generator either", function()
	for _, rel in ipairs(MODULES) do
		T.falsy(code_only(source(rel)):find("math%.randomseed"), rel .. " reseeds the global generator")
	end
end)

--============================================================================
-- the pure layer -- what makes the mod's judgement verifiable headless
--============================================================================

-- mind/* is the whole cognitive model. It must be exercisable with no game present,
-- which means it may not reach for the engine even once.
local PURE = {
	"mind/persona.lua", "mind/memory.lua", "mind/appraisal.lua", "mind/decide.lua",
}

local ENGINE_GLOBALS = {
	"managers", "Network", "tweak_data", "Global", "TimerManager",
	"Hooks", "SavePath", "ModPath", "Application", "World", "alive",
}

T.test("the cognitive model never reaches for the engine", function()
	for _, rel in ipairs(PURE) do
		local body = code_only(source(rel))
		for _, name in ipairs(ENGINE_GLOBALS) do
			T.falsy(body:find("%f[%w_]" .. name .. "%f[^%w_]"),
				rel .. " reaches for the engine global '" .. name .. "'")
		end
		T.falsy(body:find("rawget%s*%(%s*_G"), rel .. " reads _G directly")
		T.falsy(body:find("%f[%w_]_G%f[^%w_]%s*%["), rel .. " indexes _G")
	end
end)

T.test("the cognitive model performs no I/O", function()
	for _, rel in ipairs(PURE) do
		local body = code_only(source(rel))
		T.falsy(body:find("%f[%w_]io%."), rel .. " performs file I/O")
		T.falsy(body:find("%f[%w_]os%."), rel .. " reads the operating system")
	end
end)

--============================================================================
-- I3 -- no information a civilian could not perceive
--============================================================================

T.test("nothing anywhere in the mod goes looking for the players", function()
	-- The mod's whole fairness claim is that a civilian only ever knows what
	-- vanilla's own detection and alert systems told it. Enumerating the criminals,
	-- or casting a ray to find one, would be exactly the omniscience it forbids --
	-- and it would be invisible from inside the game.
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		for _, forbidden in ipairs({
			"all_criminals", "all_player_criminals", "all_AI_criminals",
			"criminal_record", "raycast", "get_criminals",
		}) do
			T.falsy(body:find(forbidden, 1, true),
				rel .. " uses '" .. forbidden .. "' -- that is information a civilian cannot have")
		end
	end
end)

--============================================================================
-- I4 -- no new alerts, netmessages or objectives
--============================================================================

T.test("the mod never emits an alert, a netmessage or an objective of its own", function()
	-- Every one of these would reach systems the mod promises not to touch: alerts
	-- drive guards and police, netmessages break host/client sync, and an objective
	-- would override mission scripting.
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		for _, forbidden in ipairs({
			"propagate_alert", "send_to_peers", "send_to_host", "LuaNetworking",
			"set_objective", "on_police_called", "call_the_police",
		}) do
			T.falsy(body:find(forbidden, 1, true), rel .. " calls '" .. forbidden .. "'")
		end
	end
end)

--============================================================================
-- no framework dependency
--============================================================================

T.test("the mod requires no framework and loads no code at runtime", function()
	-- A stated promise: it must work with SuperBLT alone. `require` would bind it to
	-- whatever else the player happens to have installed.
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		T.falsy(body:find("%f[%w_]require%s*%("), rel .. " calls require")
		for _, framework in ipairs({ "BeardLib", "NotEnoughMods", "PocoHud", "TdlcHud" }) do
			T.falsy(body:find(framework, 1, true), rel .. " references " .. framework)
		end
	end
end)

T.test("only the BLT entry points load other files", function()
	-- dofile is how init.lua composes the mod and how each entry point reaches it.
	-- Anywhere else it would be a hidden dependency loaded at an unpredictable time.
	local allowed = {
		["init.lua"] = true, ["boot.lua"] = true, ["menu.lua"] = true,
		["attach_civilian.lua"] = true, ["attach_cop.lua"] = true,
	}
	for _, rel in ipairs(MODULES) do
		if not allowed[rel] then
			local body = code_only(source(rel))
			T.falsy(body:find("%f[%w_]dofile%f[^%w_]"), rel .. " loads code at runtime")
			T.falsy(body:find("%f[%w_]loadfile%f[^%w_]"), rel .. " loads code at runtime")
			T.falsy(body:find("%f[%w_]loadstring%f[^%w_]"), rel .. " compiles code at runtime")
		end
	end
end)

--============================================================================
-- no global pollution
--============================================================================

-- Every name the file introduces as a local: `local a, b`, function parameters, and
-- for-loop control variables. Deliberately over-permissive -- its job is to keep the
-- global scan below from crying wolf, not to be a parser.
local function declared_locals(body)
	local names = {}
	local function collect(text)
		for name in text:gmatch("[%a_][%w_]*") do names[name] = true end
	end
	for list in body:gmatch("%f[%w_]local%s+([%w_%s,]+)") do collect(list) end
	for params in body:gmatch("function%s*[%w_%.:]*%s*%(([^)]*)%)") do collect(params) end
	for list in body:gmatch("%f[%w_]for%s+([%w_%s,]+)") do collect(list) end
	return names
end

T.test("no module creates a global other than the mod's own namespace", function()
	-- Catches the conditionally-created global that a load-time check would miss --
	-- one assigned inside a function body that no test happens to run. A bare
	-- `Foo = ...` at any indentation level is an assignment to _G.
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		local locals = declared_locals(body)
		-- Brace depth distinguishes a statement from a table-constructor field:
		-- `enabled = {...}` inside SPEC is a field, not an assignment to _G.
		local depth = 0
		for line in body:gmatch("[^\n]*") do
			if depth == 0 then
				local name = line:match("^%s*([%a_][%w_]*)%s*=[^=]")
				if name and not locals[name] then
					T.truthy(name == "CivilianIntelligence",
						rel .. " assigns the global '" .. name .. "'")
				end
			end
			for ch in line:gmatch("[{}]") do
				depth = depth + (ch == "{" and 1 or -1)
			end
			if depth < 0 then depth = 0 end
		end
	end
end)

T.test("nothing writes to an engine global", function()
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		for _, name in ipairs({ "managers", "tweak_data", "Global", "Hooks", "SavePath", "log" }) do
			T.falsy(body:find("%f[%w_]_G%s*%.%s*" .. name .. "%s*="), rel .. " writes _G." .. name)
			T.falsy(body:find("%f[%w_]_G%s*%[%s*[\"']" .. name), rel .. " writes _G[\"" .. name .. "\"]")
		end
	end
end)

--============================================================================
-- shipped-code hygiene
--============================================================================

T.test("no debug statements survive into the shipped mod", function()
	for _, rel in ipairs(MODULES) do
		local body = code_only(source(rel))
		T.falsy(body:find("%f[%w_]print%s*%("), rel .. " calls print -- use CI.log")
		T.falsy(body:find("%f[%w_]debug_pause"), rel .. " calls debug_pause")
	end
end)

T.test("no placeholders or unfinished work is shipped", function()
	for _, rel in ipairs(MODULES) do
		local body = source(rel) -- comments included: that is where these hide
		for _, marker in ipairs({ "TODO", "FIXME", "XXX", "HACK", "PLACEHOLDER" }) do
			T.falsy(body:find(marker, 1, true), rel .. " contains a " .. marker)
		end
	end
end)

T.test("every module stays small enough to hold in one's head", function()
	for _, rel in ipairs(MODULES) do
		local lines = 0
		for _ in source(rel):gmatch("\n") do lines = lines + 1 end
		T.lte(lines, 250, rel .. " is " .. lines .. " lines; split it")
	end
end)
