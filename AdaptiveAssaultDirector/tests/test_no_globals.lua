local mock = _G.__AAD_mock
local T = _G.__AAD_T

T.test("hygiene: modules leak no globals besides the AAD namespace", function()
	local before = {}
	for k in pairs(_G) do before[k] = true end
	mock.fresh_aad()
	mock.load_all({
		"core/util.lua", "core/log.lua", "config.lua",
		"core/budget.lua", "core/session.lua",
		"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
		"runtime/controller.lua", "runtime/hooks.lua",
		"menu.lua",
	})
	for k in pairs(_G) do
		if not before[k] and k ~= "AdaptiveAssaultDirector" then
			error("leaked global: " .. tostring(k))
		end
	end
end)
