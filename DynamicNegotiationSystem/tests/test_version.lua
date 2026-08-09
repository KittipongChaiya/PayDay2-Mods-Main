-- Dynamic Negotiation System :: version consistency
--
-- Three files carry the version and they are edited at different times. A release
-- where they disagree is the kind of thing nobody notices until a bug report
-- quotes the wrong one.

local T = _G.__DNS_T
local mock = _G.__DNS_mock
local root = _G.__DNS_ROOT or "."

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")

local function read(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then error("cannot read " .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

local mod_txt = read("mod.txt")
local init_lua = read("lua/init.lua")
local changelog = read("CHANGELOG.md")

local SEMVER = "%d+%.%d+%.%d+[%w%.%-]*"

T.test("mod.txt declares a semantic version", function()
	local v = mod_txt:match('"version"%s*:%s*"(' .. SEMVER .. ')"')
	T.neq(v, nil, "mod.txt has no usable version string")
end)

T.test("init.lua declares the same version as mod.txt", function()
	local declared = mod_txt:match('"version"%s*:%s*"(' .. SEMVER .. ')"')
	local code = init_lua:match('VERSION%s*=%s*"(' .. SEMVER .. ')"')
	T.eq(code, declared)
end)

T.test("the changelog's newest entry is that version", function()
	local declared = mod_txt:match('"version"%s*:%s*"(' .. SEMVER .. ')"')
	local newest = changelog:match("##%s*%[?(" .. SEMVER .. ")%]?")
	T.eq(newest, declared, "the top CHANGELOG entry must be the released version")
end)

T.test("mod.txt declares the SuperBLT hooks the mod actually relies on", function()
	T.truthy(mod_txt:find('"blt_version"%s*:%s*2'), "the mod targets SuperBLT")
	T.truthy(mod_txt:find("lib/setups/gamesetup"), "no gameplay entry point declared")
	T.truthy(mod_txt:find("lib/managers/menumanager"), "no menu entry point declared")
	T.truthy(mod_txt:find('"name"'), "mod.txt has no name")
	T.truthy(mod_txt:find('"description"'), "mod.txt has no description")
end)

T.test("mod.txt is valid enough to parse as a flat object", function()
	local trimmed = mod_txt:match("^%s*(.-)%s*$")
	T.eq(trimmed:sub(1, 1), "{")
	T.eq(trimmed:sub(-1), "}")
end)
