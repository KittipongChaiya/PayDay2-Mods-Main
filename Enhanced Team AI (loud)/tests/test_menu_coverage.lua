-- The options page must match the schema, and every callback it names must
-- actually be registered where the menu system looks for it.
--
-- The second half of that is not pedantry. A callback name in options.json with
-- no function behind it does not degrade to a dead button: CoreMenuItem
-- :set_callback_handler builds CoreEvent.callback(handler, handler, name), and
-- the engine's error path for a missing name calls class_name(), which asserts
-- "core:_lookup(...) is for debugging only!" and kills the game on the loading
-- screen. This suite shipped a crash of exactly that shape because it only ever
-- grepped menu.lua for the name instead of running the registration.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T
local root = _G.__ETAL_ROOT or "."

local function slurp(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then return nil end
	local body = fh:read("*a")
	fh:close()
	return body
end

local function json_keys(body)
	local out = {}
	for k in body:gmatch('"([^"]+)"%s*:') do out[k] = true end
	return out
end

local function config()
	mock.install_engine()
	mock.fresh()
	mock.load("core/util.lua")
	mock.load("core/log.lua")
	mock.load("core/events.lua")
	return mock.load("core/config.lua")
end

local options = slurp("menu/options.json")
local loc = slurp("loc/english.txt")

-- Run lua/menu.lua under a stand-in for the parts of BLT it touches, then fire
-- the MenuManagerInitialize hook exactly as the game does.
local function build_menu()
	mock.install_engine()
	_G.EnhancedTeamAILoud = nil
	_G.ModPath = root .. "/"

	local hooks = {}
	_G.Hooks = { Add = function(_, event, id, fn) hooks[event] = fn end }
	_G.MenuCallbackHandler = {}

	local loaded
	_G.MenuHelper = {
		LoadFromJsonFile = function(_, file, owner, values)
			loaded = { file = file, owner = owner, values = values }
		end,
	}

	dofile(root .. "/lua/menu.lua")
	T.truthy(hooks.MenuManagerInitialize, "menu.lua registered no MenuManagerInitialize hook")
	hooks.MenuManagerInitialize()

	return _G.MenuCallbackHandler, loaded, hooks
end

T.test("the options page and the localisation file both exist", function()
	T.truthy(options, "menu/options.json is missing")
	T.truthy(loc, "loc/english.txt is missing")
end)

T.test("every callback the page names is registered on MenuCallbackHandler", function()
	-- The regression. Anything missing here is a hard crash before the main menu.
	local handler = build_menu()
	local checked = 0
	for name in options:gmatch('"callback"%s*:%s*"([^"]+)"') do
		T.eq(type(handler[name]), "function",
			"options.json names callback '" .. name .. "' and nothing registers it")
		checked = checked + 1
	end
	T.truthy(checked > 0, "no callbacks were checked, so this test proves nothing")
end)

T.test("callbacks are not hidden on a private table", function()
	local handler, loaded = build_menu()
	local sample = options:match('"callback"%s*:%s*"([^"]+)"')
	T.truthy(handler[sample], "the menu system resolves names on MenuCallbackHandler, nowhere else")
	T.truthy(loaded, "LoadFromJsonFile was never reached")
end)

T.test("every registered callback name is ours alone", function()
	-- MenuCallbackHandler is shared with every other installed mod.
	local handler = build_menu()
	for name in pairs(handler) do
		T.truthy(tostring(name):find("^etal_"),
			"'" .. tostring(name) .. "' pollutes the shared callback namespace")
	end
end)

T.test("a toggle callback writes through to the config", function()
	local handler = build_menu()
	local ETAL = _G.EnhancedTeamAILoud
	local before = ETAL.config:get("targeting")
	handler.etal_set_targeting(nil, { value = function() return before and "off" or "on" end })
	T.ne(ETAL.config:get("targeting"), before, "the toggle did not reach the setting")
end)

T.test("a slider callback writes through to the config", function()
	local handler = build_menu()
	local ETAL = _G.EnhancedTeamAILoud
	handler.etal_set_budget_ms(nil, { value = function() return 3 end })
	T.eq(ETAL.config:get("budget_ms"), 3)
end)

T.test("a profile button applies its profile", function()
	local handler = build_menu()
	local ETAL = _G.EnhancedTeamAILoud
	handler.etal_profile_tactical()
	T.eq(ETAL.config:get("profile"), "tactical")
	T.eq(ETAL.config:get("focus_concentration"), ETAL.profiles.PROFILES.tactical.focus_concentration)
end)

T.test("the report button runs without raising", function()
	local handler = build_menu()
	T.truthy(pcall(handler.etal_report))
end)

T.test("LoadFromJsonFile is handed fully resolved values, not the sparse table", function()
	local _, loaded = build_menu()
	local C = _G.EnhancedTeamAILoud.config
	for _, key in ipairs(C:keys()) do
		T.ne(loaded.values[key], nil,
			"'" .. key .. "' has no value, so the page would render it from a duplicated default")
	end
end)

T.test("every setting in the schema has an item on the options page", function()
	local C = config()
	for _, key in ipairs(C:keys()) do
		if key ~= "profile" then
			T.truthy(options:find('"value": "' .. key .. '"', 1, true),
				"setting '" .. key .. "' has no options-page item")
		end
	end
end)

T.test("every options-page value refers to a real setting", function()
	local C = config()
	for key in options:gmatch('"value"%s*:%s*"([^"]+)"') do
		T.truthy(C.SCHEMA[key], "the options page offers '" .. key .. "', which is not a setting")
	end
end)

T.test("every item default matches the schema default", function()
	-- The duplicated-default drift the page is otherwise free to develop.
	local C = config()
	for block in options:gmatch('%{[^{}]-"value"%s*:%s*"[^"]+".-%}') do
		local key = block:match('"value"%s*:%s*"([^"]+)"')
		local spec = C.SCHEMA[key]
		if spec then
			local raw = block:match('"default"%s*:%s*([^,%s}]+)')
			T.truthy(raw, key .. " has no default on the page")
			local declared
			if spec.type == "boolean" then declared = (raw == "true")
			else declared = tonumber(raw) end
			T.eq(declared, spec.default, key .. " default disagrees with the schema")
		end
	end
end)

T.test("slider ranges on the page match the schema", function()
	local C = config()
	for block in options:gmatch('%{[^{}]-"type"%s*:%s*"slider".-%}') do
		local key = block:match('"value"%s*:%s*"([^"]+)"')
		local spec = C.SCHEMA[key]
		T.truthy(spec, "slider for unknown setting: " .. tostring(key))
		T.eq(tonumber(block:match('"min"%s*:%s*([%d%.%-]+)')), spec.min, key .. " min")
		T.eq(tonumber(block:match('"max"%s*:%s*([%d%.%-]+)')), spec.max, key .. " max")
	end
end)

T.test("every profile has a button", function()
	local C = config()
	for _, name in ipairs(C.SCHEMA.profile.values) do
		T.truthy(options:find('"etal_profile_' .. name .. '"', 1, true),
			"profile '" .. name .. "' cannot be selected")
	end
end)

T.test("every localisation id the page references is defined", function()
	local defined = json_keys(loc)
	for field, id in options:gmatch('"(%w+)"%s*:%s*"(etal_[%w_]+)"') do
		if field == "title" or field == "description" then
			T.truthy(defined[id], "the page shows '" .. id .. "', which is not localised")
		end
	end
end)

T.test("no localisation string is left empty", function()
	for id, value in loc:gmatch('"([%w_]+)"%s*:%s*"([^"]*)"') do
		T.truthy(#value > 0, "empty localisation string: " .. id)
	end
end)

T.test("the page declares no back_callback it does not register", function()
	local back = options:match('"back_callback"%s*:%s*"([^"]+)"')
	if back then
		local handler = build_menu()
		T.eq(type(handler[back]), "function", "back_callback '" .. back .. "' is not registered")
	end
end)

T.test("the manifest declares exactly two hooks and a version", function()
	local mod = slurp("mod.txt")
	T.truthy(mod, "mod.txt is missing")
	local hooks = 0
	for _ in mod:gmatch('"hook_id"') do hooks = hooks + 1 end
	T.eq(hooks, 2, "the mod promises the smallest possible hook surface")
	T.truthy(mod:find('"version"%s*:%s*"%d+%.%d+%.%d+"'), "mod.txt has no semantic version")
	T.truthy(mod:find('"blt_version"%s*:%s*2'), "mod.txt does not declare SuperBLT")
end)

T.test("the manifest version matches the code version", function()
	local declared = slurp("mod.txt"):match('"version"%s*:%s*"([^"]+)"')
	local code = slurp("lua/init.lua"):match('ETAL%.VERSION%s*=%s*"([^"]+)"')
	T.eq(code, declared, "mod.txt and init.lua disagree about the version")
end)
