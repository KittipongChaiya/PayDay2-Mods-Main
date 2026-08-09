-- Enhanced Police AI :: I6 -- no global pollution
--
-- The mod must claim exactly one name in _G. Anything else is a collision waiting
-- to happen with another mod, and it is the single easiest invariant to break by
-- accident (a forgotten `local` in any module leaks a global silently).

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function global_keys()
	local keys = {}
	for k in pairs(_G) do keys[k] = true end
	return keys
end

T.test("loading the whole mod adds exactly one global", function()
	_G.EnhancedPoliceAI = nil
	mock.install_engine()
	_G.ModPath = _G.__EPA_ROOT .. "/"

	local before = global_keys()
	before.EnhancedPoliceAI = nil

	dofile(_G.__EPA_ROOT .. "/lua/init.lua")

	local added = {}
	for k in pairs(global_keys()) do
		if not before[k] then added[#added + 1] = k end
	end
	table.sort(added)

	T.deep_eq(added, { "EnhancedPoliceAI" },
		"exactly one global expected; a leak here is a missing `local` in a module")
end)

T.test("every module keeps its namespace under the mod table", function()
	local EPA = _G.EnhancedPoliceAI
	T.truthy(EPA.util, "util is reachable through the namespace")
	T.truthy(EPA.log, "log is reachable through the namespace")
	T.eq(rawget(_G, "util"), nil, "util is not a global")
	T.eq(rawget(_G, "log_level"), nil, "no stray helper globals")
end)
