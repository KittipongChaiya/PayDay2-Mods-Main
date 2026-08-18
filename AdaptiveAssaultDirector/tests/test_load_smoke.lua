local mock = _G.__AAD_mock
local T = _G.__AAD_T

T.test("smoke: init.lua loads every module via dofile in a game-like env", function()
	_G.AdaptiveAssaultDirector = nil
	_G.ModPath = mock._root .. "/"
	-- The game has dofile; init must use it (never loadfile: repo commit 22effe7).
	local src = io.open(mock._root .. "/lua/init.lua", "r"):read("*a")
	T.falsy(src:find("loadfile", 1, true), "init.lua must not use loadfile")
	dofile(mock._root .. "/lua/init.lua")
	local AAD = _G.AdaptiveAssaultDirector
	for _, mod in ipairs({ "util", "log", "config", "budget", "session",
		"tension", "levers", "snapshot", "controller", "hooks", "selftest" }) do
		T.truthy(AAD[mod], "module missing after init: " .. mod)
	end
	T.eq(AAD.version, "0.1.0")
	-- idempotent
	local before = AAD
	dofile(mock._root .. "/lua/init.lua")
	T.eq(_G.AdaptiveAssaultDirector, before, "second init is a no-op")
	_G.ModPath = nil
end)

T.test("smoke: mod.txt is valid and wires the three entry scripts", function()
	local src = io.open(mock._root .. "/mod.txt", "r"):read("*a")
	T.truthy(src:find('"blt_version"', 1, true))
	T.truthy(src:find("lib/setups/gamesetup", 1, true))
	T.truthy(src:find("lib/managers/menumanager", 1, true))
	T.truthy(src:find("lib/managers/group_ai_states/groupaistatebesiege", 1, true))
	T.truthy(src:find('"0.1.0"', 1, true))
end)
