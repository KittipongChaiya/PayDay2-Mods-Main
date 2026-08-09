-- Civilian Intelligence :: version and manifest consistency
--
-- Three places state the version -- mod.txt, init.lua and the changelog -- and BLT
-- reads only the first. A mismatch is invisible in game and makes a bug report
-- ambiguous, so it is checked here instead of remembered.

local T = _G.__CI_T
local root = _G.__CI_ROOT or "."

local function read(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then error("cannot read " .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

local manifest = read("mod.txt")

local function field(name)
	return manifest:match('"' .. name .. '"%s*:%s*"([^"]*)"')
end

T.test("mod.txt declares a semantic version", function()
	local v = field("version")
	T.truthy(v and v:match("^%d+%.%d+%.%d+$"), "version must be MAJOR.MINOR.PATCH, got " .. tostring(v))
end)

T.test("mod.txt names the mod and its BLT generation", function()
	T.eq(field("name"), "Civilian Intelligence", "the display name")
	T.truthy(manifest:match('"blt_version"%s*:%s*2'), "blt_version must be 2 (SuperBLT)")
	T.truthy(field("description") and #field("description") > 80,
		"the description should actually describe the mod")
end)

T.test("init.lua declares the same version as mod.txt", function()
	local init_v = read("lua/init.lua"):match('VERSION%s*=%s*"([^"]+)"')
	T.eq(init_v, field("version"), "init.lua and mod.txt must agree")
end)

T.test("the changelog's newest entry is that version", function()
	local first = read("CHANGELOG.md"):match("##%s*%[?([%d%.]+)%]?")
	T.eq(first, field("version"), "the changelog's top entry must be the shipped version")
end)

T.test("every declared hook points at a script that exists", function()
	local found = 0
	for hook_id, script in manifest:gmatch('"hook_id"%s*:%s*"([^"]+)"%s*,%s*"script_path"%s*:%s*"([^"]+)"') do
		found = found + 1
		local fh = io.open(root .. "/" .. script, "r")
		T.truthy(fh, "hook '" .. hook_id .. "' points at a missing script: " .. script)
		if fh then fh:close() end
	end
	T.gte(found, 2, "at least the game and menu entry points must be declared")
end)

T.test("the hooks the mod relies on are declared", function()
	-- The civilian logic classes only exist once civilianbrain has been required, so
	-- hooking gamesetup alone would install nothing. Losing this line would make the
	-- whole mod silently inert in game while every headless test still passed.
	for _, hook_id in ipairs({
		"lib/setups/gamesetup",
		"lib/managers/menumanager",
		"lib/units/civilians/civilianbrain",
	}) do
		T.truthy(manifest:find(hook_id, 1, true), "mod.txt must declare the hook '" .. hook_id .. "'")
	end
end)

T.test("mod.txt is valid enough to parse as a flat object", function()
	T.eq(manifest:match("^%s*(.)"), "{", "starts with an object")
	T.eq(manifest:match("(.)%s*$"), "}", "ends with an object")
	local depth = 0
	for ch in manifest:gmatch("[{}]") do
		depth = depth + (ch == "{" and 1 or -1)
		T.gte(depth, 0, "braces must never close below zero")
	end
	T.eq(depth, 0, "braces must balance")
end)
