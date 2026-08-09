-- Enhanced Police AI :: version consistency
--
-- Three places carry the version and all three ship to the user: the manifest the
-- launcher reads, the runtime constant the log line prints, and the changelog.
-- They drift silently, so they are asserted rather than trusted.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

local function read(path)
	local fh = io.open(path, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	return body
end

T.test("mod.txt is present and declares the SuperBLT fields the launcher needs", function()
	local body = read(root .. "/mod.txt")
	T.truthy(body, "mod.txt exists")
	T.truthy(body:find('"name"', 1, true), "declares a name")
	T.truthy(body:find('"version"', 1, true), "declares a version")
	T.truthy(body:find('"blt_version"%s*:%s*2'), "declares blt_version 2")
	T.truthy(body:find("lib/setups/gamesetup", 1, true), "hooks the gameplay entry point")
	T.truthy(body:find("lib/managers/menumanager", 1, true), "hooks the menu entry point")
end)

T.test("mod.txt version matches the runtime constant", function()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")

	local body = read(root .. "/mod.txt")
	local declared = body:match('"version"%s*:%s*"([^"]+)"')
	T.truthy(declared, "mod.txt carries a version string")
	T.eq(_G.EnhancedPoliceAI.VERSION, declared, "runtime VERSION matches mod.txt")
end)

T.test("the changelog's newest entry is the shipped version", function()
	local body = read(root .. "/CHANGELOG.md")
	T.truthy(body, "CHANGELOG.md exists")
	local first = body:match("##%s*%[?([%d%.]+)")
	T.eq(first, _G.EnhancedPoliceAI.VERSION, "newest changelog entry matches VERSION")
end)
