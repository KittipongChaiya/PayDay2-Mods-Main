-- Dynamic Negotiation System :: menu, localization and options coverage
--
-- A balancing knob nobody can reach is not configurable. This checks the three
-- files that have to agree -- config.lua's SPEC, menu/options.json and
-- loc/english.txt -- and fails if any of them drifts out of step with the others.

local T = _G.__DNS_T
local mock = _G.__DNS_mock
local root = _G.__DNS_ROOT or "."

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")

local DNS = _G.DynamicNegotiation
local SPEC = DNS.config.SPEC

local function read(rel)
	local fh = io.open(root .. "/" .. rel, "r")
	if not fh then error("cannot read " .. rel) end
	local body = fh:read("*a")
	fh:close()
	return body
end

local options = read("menu/options.json")
local localization = read("loc/english.txt")
local menu_lua = read("lua/menu.lua")

T.test("every setting has an options-menu item bound to it", function()
	for key in pairs(SPEC) do
		T.truthy(options:find('"value"%s*:%s*"' .. key .. '"'),
			"menu/options.json has no item for setting '" .. key .. "'")
	end
end)

T.test("every options item has a title, a description and a callback", function()
	local items = 0
	for block in options:gmatch("{(.-)}") do
		if block:find('"value"') then
			items = items + 1
			T.truthy(block:find('"title"'), "an options item has no title")
			T.truthy(block:find('"description"'), "an options item has no description")
			T.truthy(block:find('"callback"'), "an options item has no callback")
		end
	end
	T.lt(10, items, "the options page should expose the balance surface")
end)

T.test("every options item points at a real setting", function()
	for key in options:gmatch('"value"%s*:%s*"([%w_]+)"') do
		T.truthy(SPEC[key], "menu/options.json binds to unknown setting '" .. key .. "'")
	end
end)

T.test("every localization key an options item references actually exists", function()
	local referenced = 0
	for field, key in options:gmatch('"(title)"%s*:%s*"([%w_]+)"') do
		referenced = referenced + 1
		T.truthy(localization:find('"' .. key .. '"'),
			"loc/english.txt is missing " .. field .. " key '" .. key .. "'")
	end
	for field, key in options:gmatch('"(description)"%s*:%s*"([%w_]+)"') do
		referenced = referenced + 1
		T.truthy(localization:find('"' .. key .. '"'),
			"loc/english.txt is missing " .. field .. " key '" .. key .. "'")
	end
	T.lt(20, referenced, "the options page should be fully localized")
end)

T.test("every setting has a localized title and description", function()
	for key in pairs(SPEC) do
		T.truthy(localization:find('"dns_' .. key .. '_title"'), "no title for '" .. key .. "'")
		T.truthy(localization:find('"dns_' .. key .. '_desc"'), "no description for '" .. key .. "'")
	end
end)

T.test("the menu page itself is titled and described", function()
	T.truthy(localization:find('"dns_menu_title"'))
	T.truthy(localization:find('"dns_menu_desc"'))
	T.truthy(options:find('"parent_menu_id"%s*:%s*"blt_options"'),
		"the page must hang off the BLT options menu")
end)

T.test("no localization key is left orphaned", function()
	for key in localization:gmatch('"(dns_[%w_]+)"%s*:') do
		local setting = key:match("^dns_(.+)_title$") or key:match("^dns_(.+)_desc$")
		if setting and setting ~= "menu" then
			T.truthy(SPEC[setting], "loc/english.txt describes unknown setting '" .. setting .. "'")
		end
	end
end)

T.test("every callback an options item names is actually registered", function()
	-- Registration is generated from SPEC rather than written out per setting, so
	-- this runs the real registration and inspects the result -- which is a stronger
	-- check than grepping for a literal assignment.
	_G.ModPath = root .. "/"
	_G.Hooks = nil -- skip the BLT wiring; only the callback factory is under test
	dofile(root .. "/lua/menu.lua")

	local handler = {}
	local n = _G.DynamicNegotiation.register_menu_callbacks(handler)
	T.lt(10, n, "the registration should cover the whole balance surface")

	for callback in options:gmatch('"callback"%s*:%s*"([%w_]+)"') do
		T.eq(type(handler[callback]), "function",
			"no menu callback registered for '" .. callback .. "'")
	end
	T.truthy(menu_lua:find("register_menu_callbacks"), "menu.lua must expose the factory")
end)

T.test("a menu callback writes through the validating setter", function()
	_G.ModPath = root .. "/"
	_G.Hooks = nil
	dofile(root .. "/lua/menu.lua")
	local DNS2 = _G.DynamicNegotiation
	DNS2.config.reset()

	local handler = {}
	DNS2.register_menu_callbacks(handler)

	handler[DNS2.menu_callback_name("max_extra_anticipation_s")](nil,
		{ value = function() return 1e9 end })
	T.eq(DNS2.config.get("max_extra_anticipation_s"), SPEC.max_extra_anticipation_s.max,
		"an out-of-range menu value must be clamped, not stored")

	handler[DNS2.menu_callback_name("enabled")](nil, { value = function() return "off" end })
	T.eq(DNS2.config.get("enabled"), false)
end)

T.test("options defaults agree with the setting defaults", function()
	for block in options:gmatch("{(.-)}") do
		local key = block:match('"value"%s*:%s*"([%w_]+)"')
		if key and SPEC[key] then
			local raw = block:match('"default"%s*:%s*([^,%s}]+)')
			T.neq(raw, nil, "no default declared for '" .. key .. "'")
			local declared
			if raw == "true" then declared = true
			elseif raw == "false" then declared = false
			else declared = tonumber(raw) end
			T.eq(declared, SPEC[key].default, "options default disagrees for '" .. key .. "'")
		end
	end
end)

T.test("every slider declares the same range the setting enforces", function()
	for block in options:gmatch("{(.-)}") do
		local key = block:match('"value"%s*:%s*"([%w_]+)"')
		if key and SPEC[key] and SPEC[key].type == "number" then
			T.eq(tonumber(block:match('"min"%s*:%s*([%-%d%.]+)')), SPEC[key].min,
				"min disagrees for '" .. key .. "'")
			T.eq(tonumber(block:match('"max"%s*:%s*([%-%d%.]+)')), SPEC[key].max,
				"max disagrees for '" .. key .. "'")
		end
	end
end)
