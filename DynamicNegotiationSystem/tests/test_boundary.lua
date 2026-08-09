-- Dynamic Negotiation System :: architectural boundary
--
-- The mod's judgement is verifiable headless only because the decision core never
-- touches the game. That is an architectural claim, and claims rot -- so it is
-- checked mechanically here rather than left to review.
--
--   negotiation/*  pure arithmetic. No engine, no globals, no I/O, no randomness.
--   levers/*       may act on objects handed TO them, but must never reach for a
--                  global to find one.
--   runtime/*      the only place allowed to read `managers` and friends.

local T = _G.__DNS_T
local root = _G.__DNS_ROOT or "."

local function source(rel)
	local fh = io.open(root .. "/lua/" .. rel, "r")
	if not fh then error("cannot read lua/" .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

-- Strip comments and string literals before scanning: this file, and the modules
-- it inspects, discuss `managers` in prose constantly, and a comment must not be
-- mistaken for a dependency.
local function code_only(text)
	text = text:gsub("%-%-%[%[.-%]%]", " ")
	text = text:gsub("%-%-[^\n]*", " ")
	text = text:gsub('"[^"\n]*"', '""')
	text = text:gsub("'[^'\n]*'", "''")
	return text
end

local PURE = { "negotiation/weights.lua", "negotiation/value.lua", "negotiation/policy.lua" }
local LEVERS = {
	"levers/anticipation.lua", "levers/force.lua",
	"levers/control_window.lua", "levers/trade.lua",
}

-- Engine globals. Matched as whole words so `managers` in an identifier like
-- `managers_seen` would still be caught, but `DNS.log` never is.
local ENGINE_GLOBALS = {
	"managers", "Network", "tweak_data", "Global", "TimerManager",
	"Hooks", "SavePath", "ModPath", "Application", "alive",
}

local function assert_no_globals(files, label)
	for _, rel in ipairs(files) do
		local body = code_only(source(rel))
		for _, name in ipairs(ENGINE_GLOBALS) do
			T.falsy(body:find("%f[%w_]" .. name .. "%f[^%w_]"),
				label .. ": " .. rel .. " reaches for the engine global '" .. name .. "'")
		end
		T.falsy(body:find("rawget%s*%(%s*_G"), label .. ": " .. rel .. " reads _G directly")
		T.falsy(body:find("%f[%w_]_G%f[^%w_]%s*%["), label .. ": " .. rel .. " indexes _G")
	end
end

T.test("the decision core never reaches for the engine", function()
	assert_no_globals(PURE, "pure layer")
end)

T.test("the decision core performs no I/O", function()
	for _, rel in ipairs(PURE) do
		local body = code_only(source(rel))
		T.falsy(body:find("%f[%w_]io%."), rel .. " performs file I/O")
		T.falsy(body:find("%f[%w_]os%."), rel .. " reads the operating system")
		T.falsy(body:find("%f[%w_]loadfile%f[^%w_]"), rel .. " loads code at runtime")
		T.falsy(body:find("%f[%w_]dofile%f[^%w_]"), rel .. " loads code at runtime")
	end
end)

T.test("the levers act only on what they are handed, never on globals they find", function()
	assert_no_globals(LEVERS, "levers")
end)

T.test("nothing anywhere in the mod uses randomness", function()
	-- Determinism is a stated guarantee: identical state must produce identical
	-- police behaviour, in a game where the host drives every client.
	local modules = {}
	for _, rel in ipairs(PURE) do modules[#modules + 1] = rel end
	for _, rel in ipairs(LEVERS) do modules[#modules + 1] = rel end
	for _, rel in ipairs({
		"core/util.lua", "core/session.lua", "core/capabilities.lua", "config.lua",
		"runtime/snapshot.lua", "runtime/controller.lua", "runtime/hooks.lua",
		"log.lua", "init.lua", "boot.lua", "menu.lua", "selftest.lua",
	}) do
		modules[#modules + 1] = rel
	end

	for _, rel in ipairs(modules) do
		local body = code_only(source(rel))
		T.falsy(body:find("math%.random"), rel .. " uses math.random")
		T.falsy(body:find("%f[%w_]os%.time%f[^%w_]"), rel .. " uses wall-clock time")
	end
end)

T.test("only the runtime layer reads the live game", function()
	-- If this ever fails, the module that changed has taken a dependency the
	-- headless suite cannot exercise -- move the read into runtime/snapshot.lua.
	local allowed = {
		["runtime/snapshot.lua"] = true,
		["runtime/controller.lua"] = true,
		["runtime/hooks.lua"] = true,
		["boot.lua"] = true,
		["menu.lua"] = true,
		["init.lua"] = true,
		["selftest.lua"] = true,
		["config.lua"] = true, -- SavePath, for settings persistence only
		["log.lua"] = true,    -- the engine's global log() sink
	}
	for _, rel in ipairs({
		"core/util.lua", "core/session.lua", "core/capabilities.lua",
		"negotiation/weights.lua", "negotiation/value.lua", "negotiation/policy.lua",
		"levers/anticipation.lua", "levers/force.lua",
		"levers/control_window.lua", "levers/trade.lua",
	}) do
		T.falsy(allowed[rel], "test bookkeeping: " .. rel .. " is listed as both pure and allowed")
		local body = code_only(source(rel))
		T.falsy(body:find("%f[%w_]managers%f[^%w_]"), rel .. " reads managers directly")
	end
end)
