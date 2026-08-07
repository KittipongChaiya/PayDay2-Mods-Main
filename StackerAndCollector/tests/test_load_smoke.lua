-- Stacker And Collector :: end-to-end boot
--
-- Runs the mod the way the game does: init.lua loads every module, boot.lua
-- installs the hooks, and the tweak-data post-hook fires. If a module has a
-- syntax error or a load-order mistake, this is what catches it.

local mock = _G.__SNC_mock
local T = _G.__SNC_T

T.test("every module loads and exposes its surface", function()
	local SNC = mock.fresh(mock.tweak_data())

	T.truthy(SNC._loaded)
	T.eq(SNC.VERSION, "1.1.0")
	T.truthy(SNC.log)
	T.truthy(SNC.config)
	T.truthy(SNC.catalog)
	T.truthy(SNC.patch)
	T.truthy(SNC.hooks)
end)

T.test("the mod occupies exactly one global", function()
	local before = {}

	for key in pairs(_G) do
		before[key] = true
	end

	_G.StackerAndCollector = nil
	dofile(mock.root .. "/lua/init.lua")

	local added = {}

	for key in pairs(_G) do
		if not before[key] then
			added[#added + 1] = key
		end
	end

	T.eq(#added, 0, "no new globals beyond the namespace, which already existed")
	T.truthy(_G.StackerAndCollector)
end)

T.test("loading twice is a no-op", function()
	local SNC = mock.fresh(mock.tweak_data())

	SNC.config.settings.stack_cap = 777
	dofile(mock.root .. "/lua/init.lua")
	T.eq(SNC.config:get("stack_cap"), 777, "the second load did not reset anything")
end)

T.test("boot.lua wires the whole thing up", function()
	mock.install_hooks()

	_G.TweakData = {
		init = function()
		end
	}
	_G.PlayerManager = {
		add_special = function()
		end,
		can_pickup_equipment = function()
		end
	}

	local tweak = mock.tweak_data()

	_G.StackerAndCollector = nil
	_G.tweak_data = tweak

	dofile(mock.root .. "/lua/boot.lua")

	local SNC = _G.StackerAndCollector

	T.truthy(SNC, "the namespace exists")
	T.truthy(mock.attachment("StackerAndCollector_TweakDataInit"))
	T.truthy(mock.attachment("StackerAndCollector_AddSpecial"))
	T.truthy(mock.attachment("StackerAndCollector_CanPickup"))
	T.truthy(tweak.equipments.specials.planks.max_quantity, "and the items are patched")
end)

T.test("boot survives being run from both hook points", function()
	mock.install_hooks()

	_G.StackerAndCollector = nil
	_G.tweak_data = mock.tweak_data()

	dofile(mock.root .. "/lua/boot.lua")

	local count = #mock.attached

	dofile(mock.root .. "/lua/boot.lua")
	T.eq(#mock.attached, count, "nothing is attached a second time")
end)

T.test("the whole boot works with no tweak data at all yet", function()
	mock.install_hooks()

	_G.StackerAndCollector = nil
	_G.tweak_data = nil

	dofile(mock.root .. "/lua/boot.lua")

	local SNC = _G.StackerAndCollector

	T.truthy(SNC._loaded, "loading does not depend on tweak data existing")

	-- ...and the post-hook still does the work when the game gets there.
	local tweak = mock.tweak_data()

	_G.tweak_data = tweak
	mock.attachment("StackerAndCollector_TweakDataInit").fn(tweak)
	T.eq(tweak.equipments.specials.planks.max_quantity, 100)
end)

T.test("a broken module is reported, not fatal", function()
	-- Stand up a mod tree whose log.lua does not compile, and load it. The game
	-- must survive a mod file it cannot parse; the mod's job is to say so.
	local sandbox = mock.root .. "/tests/tmp/broken/"

	-- Whichever of these the host shell understands; the staging assert below
	-- catches the case where neither did.
	os.execute('mkdir -p "' .. sandbox .. 'lua"')
	os.execute('mkdir "' .. (sandbox .. "lua"):gsub("/", "\\") .. '"')

	local real = io.open(mock.root .. "/lua/init.lua", "r")
	local init_source = real:read("*a")

	real:close()

	local copy = io.open(sandbox .. "lua/init.lua", "w")

	T.truthy(copy, "could not stage the sandbox")
	copy:write(init_source)
	copy:close()

	local broken = io.open(sandbox .. "lua/log.lua", "w")

	broken:write("this is not lua ((( ")
	broken:close()

	local previous_mod_path = _G.ModPath

	_G.StackerAndCollector = nil
	_G.ModPath = sandbox
	mock.log_lines = {}

	local ok = pcall(dofile, sandbox .. "lua/init.lua")

	_G.ModPath = previous_mod_path

	T.truthy(ok, "loading must not raise")
	T.truthy(_G.StackerAndCollector._loaded, "and must still finish")

	local reported = false

	for _, line in ipairs(mock.log_lines) do
		if line:find("could not load log.lua", 1, true) then
			reported = true
		end
	end

	T.truthy(reported, "the failure is written to the game log")
end)

T.test("the localization file lists every key the menu asks for", function()
	local function read(path)
		local file = io.open(mock.root .. path, "r")

		T.truthy(file, "could not open " .. path)

		local content = file:read("*a")

		file:close()

		return content
	end

	local menu = read("/menu/options.json")
	local loc = read("/loc/english.txt")

	for key in menu:gmatch('"title":%s*"([%w_]+)"') do
		T.truthy(loc:find('"' .. key .. '"', 1, true), "missing localization for " .. key)
	end

	for key in menu:gmatch('"description":%s*"([%w_]+)"') do
		T.truthy(loc:find('"' .. key .. '"', 1, true), "missing localization for " .. key)
	end
end)

T.test("every menu callback named in the json exists in menu.lua", function()
	local function read(path)
		local file = io.open(mock.root .. path, "r")
		local content = file:read("*a")

		file:close()

		return content
	end

	local menu = read("/menu/options.json")
	local source = read("/lua/menu.lua")

	for key in menu:gmatch('"callback":%s*"([%w_]+)"') do
		T.truthy(source:find("MenuCallbackHandler." .. key, 1, true), "no handler for " .. key)
	end
end)

T.test("every menu value maps to a real setting", function()
	local SNC = mock.fresh(mock.tweak_data())
	local file = io.open(mock.root .. "/menu/options.json", "r")
	local menu = file:read("*a")

	file:close()

	for key in menu:gmatch('"value":%s*"([%w_]+)"') do
		T.truthy(SNC.config.SPEC[key], "menu references unknown setting " .. key)
	end
end)

T.test("mod.txt declares the hooks the mod relies on", function()
	local file = io.open(mock.root .. "/mod.txt", "r")
	local manifest = file:read("*a")

	file:close()

	T.truthy(manifest:find("lib/tweak_data/tweakdata", 1, true))
	T.truthy(manifest:find("lib/managers/playermanager", 1, true))
	T.truthy(manifest:find("lib/managers/menumanager", 1, true))
	T.truthy(manifest:find('"version": "' .. mock.fresh(mock.tweak_data()).VERSION .. '"', 1, true), "mod.txt version must match SNC.VERSION")
end)
