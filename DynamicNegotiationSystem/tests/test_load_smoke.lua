-- Dynamic Negotiation System :: load smoke test
--
-- Every module must parse under LuaJIT 5.1 semantics and load in the order
-- init.lua declares, with nothing but the engine stand-ins present. This is the
-- test that catches a syntax error or a load-order mistake before the game does --
-- in-game, a failed module is a silent no-op rather than a visible error.

local T = _G.__DNS_T
local mock = _G.__DNS_mock
local root = _G.__DNS_ROOT or "."

local MODULES = {
	"log.lua",
	"core/util.lua",
	"config.lua",
	"core/session.lua",
	"core/capabilities.lua",
	"negotiation/weights.lua",
	"negotiation/value.lua",
	"negotiation/policy.lua",
	"runtime/snapshot.lua",
	"levers/anticipation.lua",
	"levers/force.lua",
	"levers/control_window.lua",
	"levers/trade.lua",
	"runtime/controller.lua",
	"runtime/hooks.lua",
	"selftest.lua",
}

T.test("every module parses", function()
	for _, rel in ipairs(MODULES) do
		local chunk, err = loadfile(root .. "/lua/" .. rel)
		T.truthy(chunk, rel .. " does not parse: " .. tostring(err))
	end
	for _, rel in ipairs({ "init.lua", "boot.lua", "menu.lua" }) do
		local chunk, err = loadfile(root .. "/lua/" .. rel)
		T.truthy(chunk, rel .. " does not parse: " .. tostring(err))
	end
end)

T.test("init.lua loads every module in the list, and lists every module that exists", function()
	local fh = io.open(root .. "/lua/init.lua", "r")
	local body = fh:read("*a")
	fh:close()

	for _, rel in ipairs(MODULES) do
		T.truthy(body:find(rel, 1, true), "init.lua does not load " .. rel)
	end

	for rel in body:gmatch('load_module%("([%w_/%.]+)"%)') do
		local chunk = loadfile(root .. "/lua/" .. rel)
		T.truthy(chunk, "init.lua loads a module that does not parse or exist: " .. rel)
	end
end)

T.test("the whole mod loads in declared order with only engine stand-ins present", function()
	mock.fresh_dns()
	mock.install_engine()
	for _, rel in ipairs(MODULES) do
		local ok, err = pcall(mock.load, rel)
		T.truthy(ok, rel .. " failed to load: " .. tostring(err))
	end
end)

T.test("a fully loaded mod exposes its public surface", function()
	local DNS = _G.DynamicNegotiation
	for _, name in ipairs({
		"util", "log", "config", "session", "capabilities",
		"weights", "value", "policy", "snapshot",
		"lever_anticipation", "lever_force", "lever_control_window", "lever_trade",
		"controller", "hooks", "selftest",
	}) do
		T.neq(DNS[name], nil, "the namespace is missing " .. name)
	end
end)

T.test("the mod claims exactly one global", function()
	-- Anything else would be namespace pollution in a game that loads dozens of mods
	-- into one Lua state.
	local claimed = {}
	for name in pairs(_G) do
		if name:find("^Dynamic") or name:find("^DNS") then claimed[#claimed + 1] = name end
	end
	T.eq(#claimed, 1, "expected only DynamicNegotiation, found: " .. table.concat(claimed, ", "))
	T.eq(claimed[1], "DynamicNegotiation")
end)

T.test("loading twice is harmless -- both entry points call init", function()
	mock.fresh_dns()
	mock.install_engine()
	for _, rel in ipairs(MODULES) do mock.load(rel) end
	for _, rel in ipairs(MODULES) do
		local ok = pcall(mock.load, rel)
		T.truthy(ok, rel .. " is not safe to load twice")
	end
end)

T.test("the in-game selftest runs against a bare namespace without throwing", function()
	local DNS = _G.DynamicNegotiation
	local ok, report = pcall(DNS.selftest)
	T.truthy(ok, "selftest threw: " .. tostring(report))
	T.eq(type(report), "table")
	T.neq(report.ok, nil)
end)
