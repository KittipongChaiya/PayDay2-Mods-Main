-- Whole-mod load: every module, in the order init.lua uses, under a bare engine.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T
local root = _G.__ETAL_ROOT or "."

-- The load order, read out of init.lua so the two cannot drift apart.
local function init_order()
	local fh = io.open(root .. "/lua/init.lua", "r")
	local body = fh:read("*a")
	fh:close()
	local out = {}
	for rel in body:gmatch('load_module%("([^"]+)"%)') do out[#out + 1] = rel end
	return out
end

local function load_all()
	mock.install_engine({ groupai = { whisper_mode = true, enemy_weapons_hot = false } })
	local ns = mock.fresh()
	for _, rel in ipairs(init_order()) do mock.load(rel) end
	return ns
end

T.test("init.lua names at least twenty modules", function()
	T.truthy(#init_order() >= 20, "the load order looks truncated")
end)

T.test("every module init.lua names exists on disk", function()
	for _, rel in ipairs(init_order()) do
		local fh = io.open(root .. "/lua/" .. rel, "r")
		T.truthy(fh, "init.lua loads a module that is not there: " .. rel)
		if fh then fh:close() end
	end
end)

T.test("the whole mod loads in init order without raising", function()
	T.truthy(pcall(load_all))
end)

T.test("loading twice is harmless", function()
	load_all()
	T.truthy(pcall(function()
		for _, rel in ipairs(init_order()) do mock.load(rel) end
	end), "both hook entry points load the mod; the second must be a no-op")
end)

T.test("a full load publishes every expected module", function()
	local ns = load_all()
	for _, name in ipairs({
		"util", "log", "events", "config", "profiles", "budget", "blackboard",
		"gate", "patch", "interop", "geometry", "roster", "threats",
		"threat_score", "target_matrix", "focus_fire", "roles", "commander",
		"priority", "cadence", "cover", "controller", "diagnostics",
	}) do
		T.truthy(ns[name], "ETAL." .. name .. " is missing after a full load")
	end
end)

T.test("a full load creates exactly one global", function()
	-- Snapshot the globals, load, and diff. Anything new that is not ours is
	-- pollution -- the thing that makes two mods conflict for no visible reason.
	mock.install_engine({ groupai = { whisper_mode = true, enemy_weapons_hot = false } })
	-- Earlier tests leave the namespace behind; clear it so the diff is honest.
	_G.EnhancedTeamAILoud = nil
	local before = {}
	for k in pairs(_G) do before[k] = true end
	mock.fresh()
	for _, rel in ipairs(init_order()) do mock.load(rel) end

	local added = {}
	for k in pairs(_G) do
		if not before[k] then added[#added + 1] = tostring(k) end
	end
	table.sort(added)
	T.eq(table.concat(added, ","), "EnhancedTeamAILoud",
		"unexpected globals created: " .. table.concat(added, ", "))
end)

T.test("a fresh load has installed nothing into the engine", function()
	mock.install_engine({ groupai = { whisper_mode = true, enemy_weapons_hot = false } })
	local before = mock.fingerprint()
	mock.fresh()
	for _, rel in ipairs(init_order()) do mock.load(rel) end
	local ok, differing = mock.fingerprints_equal(before, mock.fingerprint())
	T.truthy(ok, "loading the mod patched the engine before any alarm: " .. tostring(differing))
end)

T.test("every seam is registered but none is installed", function()
	local ns = load_all()
	T.eq(ns.patch:count(), 3, "the mod declares exactly the seams it documents")
	T.falsy(ns.patch:installed())
end)

T.test("the selftest passes on a fresh load", function()
	local ns = load_all()
	local ok, results = ns.diagnostics.selftest()
	local failed = {}
	for _, r in ipairs(results) do
		if not r.ok then failed[#failed + 1] = r.name end
	end
	T.truthy(ok, "selftest failed: " .. table.concat(failed, ", "))
end)

T.test("report works immediately after loading", function()
	local ns = load_all()
	local lines = ns.diagnostics.report({ quiet = true })
	T.truthy(#lines > 0)
end)

T.test("the mod is inert on a client", function()
	local ns = load_all()
	mock.set_server(false)
	mock.groupai():_go_loud()
	ns.controller:update(1, 0.016)
	T.eq(ns.blackboard:count(), 0)
	T.falsy(ns.patch:installed(), "a client instance must never patch anything")
end)

T.test("a whole stealth heist leaves the engine untouched", function()
	mock.install_engine({ groupai = { whisper_mode = true, enemy_weapons_hot = false } })
	local before = mock.fingerprint()
	local ns = mock.fresh()
	for _, rel in ipairs(init_order()) do mock.load(rel) end
	ns.controller:attach()

	for frame = 1, 3000 do ns.controller:update(frame * 0.016, 0.016) end

	local ok, differing = mock.fingerprints_equal(before, mock.fingerprint())
	T.truthy(ok, "an engine function was replaced during stealth: " .. tostring(differing))
	T.eq(ns.controller:ticks(), 0)
end)

T.test("the alarm installs the seams, and only then", function()
	mock.install_engine({ groupai = { whisper_mode = true, enemy_weapons_hot = false } })
	local before = mock.fingerprint()
	local ns = mock.fresh()
	for _, rel in ipairs(init_order()) do mock.load(rel) end
	ns.controller:attach()
	ns.controller:update(1, 0.016)
	T.truthy(mock.fingerprints_equal(before, mock.fingerprint()))

	mock.groupai():_go_loud()
	T.truthy(ns.patch:installed())
	T.falsy(mock.fingerprints_equal(before, mock.fingerprint()))
end)
