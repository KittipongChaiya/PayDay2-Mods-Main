-- Auto Loot Bots :: unit tests for combat-AI detection (v5.7)
--
-- The property that matters most here is a NEGATIVE one: what detection is not
-- allowed to do. The database is a list of guesses about other people's mods --
-- nobody here has read their source -- so it must never be able to switch off a
-- behaviour that keeps bots alive. A wrong guess should cost a log line, not a
-- crew.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/detect_db.lua")
	mock.load("providers/detect.lua")
	return _G.AutoLootBots
end

--============================================================================
-- classification
--============================================================================

T.test("a listed mod that is installed is found", function()
	local ALB = load()
	local entries = { { id = "Better Bots", label = "Better Bots", kind = "folder",
		overlap = { "engage" }, note = "n" } }
	local found = ALB.provider_detect.classify(entries, { ["Better Bots"] = true }, {})
	T.eq(#found, 1)
	T.eq(found[1].label, "Better Bots")
end)

T.test("a listed mod that is not installed is not found", function()
	local ALB = load()
	local entries = { { id = "Better Bots", label = "Better Bots", kind = "folder",
		overlap = {}, note = "n" } }
	T.eq(#ALB.provider_detect.classify(entries, { ["Some Other Mod"] = true }, {}), 0)
end)

T.test("a global-kind entry is matched against globals, not folders", function()
	local ALB = load()
	local entries = { { id = "SomeGlobal", label = "Some Mod", kind = "global",
		overlap = {}, note = "n" } }
	T.eq(#ALB.provider_detect.classify(entries, { SomeGlobal = true }, {}), 0,
		"a folder of that name must not satisfy a global probe")
	T.eq(#ALB.provider_detect.classify(entries, {}, { SomeGlobal = true }), 1)
end)

T.test("findings are ordered deterministically", function()
	local ALB = load()
	local entries = {
		{ id = "zeta", label = "Z", kind = "folder", overlap = {}, note = "n" },
		{ id = "alpha", label = "A", kind = "folder", overlap = {}, note = "n" },
	}
	local found = ALB.provider_detect.classify(entries, { zeta = true, alpha = true }, {})
	T.eq(found[1].id, "alpha")
	T.eq(found[2].id, "zeta")
end)

T.test("classification tolerates an empty or absent environment", function()
	local ALB = load()
	T.eq(#ALB.provider_detect.classify(nil, nil, nil), 0)
	T.eq(#ALB.provider_detect.classify({}, {}, {}), 0)
end)

--============================================================================
-- THE CAP: detection can never disable survival
--============================================================================

T.test("only withdrawable capabilities can ever be withdrawn", function()
	-- The entry below claims to overlap with everything, including retreat. The cap
	-- must hold anyway -- that is the entire point of expressing it separately from
	-- the data.
	local ALB = load()
	local findings = { { id = "x", label = "X", overlap = {
		"engage", "retreat", "regroup", "assist", "escort",
		"target_selection", "suppression", "flanking",
		"advanced_positioning", "combat_planning",
	} } }
	local withdrawn = ALB.provider_detect.withdrawn(findings, { assist = true, escort = true })
	T.truthy(withdrawn.assist)
	T.truthy(withdrawn.escort)
	T.falsy(withdrawn.retreat, "detection must never be able to stop bots retreating")
	T.falsy(withdrawn.regroup, "detection must never be able to stop bots regrouping")
	T.falsy(withdrawn.engage)
end)

T.test("the shipped database can only ever withdraw the deprecated behaviours", function()
	-- Read from the shipped data rather than a fixture: if somebody adds `retreat`
	-- to WITHDRAWABLE, this fails, which is exactly when it should.
	local ALB = load()
	local DB = ALB.provider_detect_db
	for cap in pairs(DB.WITHDRAWABLE) do
		T.truthy(ALB.provider_contract.is_deprecated(cap),
			cap .. " is withdrawable but is not a deprecated capability")
	end
	T.falsy(DB.WITHDRAWABLE.retreat)
	T.falsy(DB.WITHDRAWABLE.regroup)
end)

T.test("every shipped database entry names real capabilities", function()
	-- A typo in an overlap list would silently never match anything.
	local ALB = load()
	for _, entry in ipairs(ALB.provider_detect_db.ENTRIES) do
		T.eq(type(entry.id), "string")
		T.eq(type(entry.label), "string")
		T.truthy(entry.kind == "folder" or entry.kind == "global",
			entry.id .. " has an unknown kind: " .. tostring(entry.kind))
		for _, cap in ipairs(entry.overlap or {}) do
			T.truthy(ALB.provider_contract.is_capability(cap),
				entry.id .. " lists an unknown capability: " .. tostring(cap))
		end
	end
end)

T.test("withdraws refuses anything outside the withdrawable set", function()
	local ALB = load()
	ALB.provider_detect._findings = { { id = "x", label = "X",
		overlap = { "retreat", "assist" } } }
	T.truthy(ALB.provider_detect:withdraws("assist"))
	T.falsy(ALB.provider_detect:withdraws("retreat"))
	T.falsy(ALB.provider_detect:withdraws("engage"))
	T.falsy(ALB.provider_detect:withdraws("not_a_capability"))
end)

--============================================================================
-- probing the environment
--============================================================================

T.test("no BLT means no findings, not an error", function()
	local ALB = load()
	T.eq(#ALB.provider_detect:run(), 0)
end)

T.test("a BLT that throws yields no findings", function()
	local ALB = load()
	_G.BLT = { Mods = { Mods = function() error("mod list unavailable") end } }
	T.eq(#ALB.provider_detect:run(), 0)
	_G.BLT = nil
end)

T.test("an installed listed mod is detected through the BLT mod list", function()
	local ALB = load()
	_G.BLT = { Mods = { Mods = function()
		return { { GetName = function() return "Better Bots" end } }
	end } }
	local found = ALB.provider_detect:run()
	T.eq(#found, 1)
	T.eq(found[1].label, "Better Bots")
	T.truthy(ALB.provider_detect:describe():find("Better Bots", 1, true))
	_G.BLT = nil
end)

T.test("detection is reported once per session, not once per scan", function()
	local ALB = load()
	ALB.settings = { log_level = 3 }
	ALB.logger:configure()
	_G.BLT = { Mods = { Mods = function()
		return { { GetName = function() return "Better Bots" end } }
	end } }
	mock.clear_log()
	for _ = 1, 5 do ALB.provider_detect:run() end
	local mentions = 0
	for _, line in ipairs(mock.log_lines()) do
		if line:find("detected AI mod", 1, true) then mentions = mentions + 1 end
	end
	T.eq(mentions, 1, "expected one report, got " .. mentions)
	_G.BLT = nil
end)

T.test("reset clears the findings and lets a new heist report again", function()
	local ALB = load()
	ALB.provider_detect._findings = { { id = "x", label = "X", overlap = {} } }
	ALB.provider_detect._reported = true
	ALB.provider_detect:reset()
	T.eq(#ALB.provider_detect:findings(), 0)
	T.eq(ALB.provider_detect:describe(), "no other AI mods detected")
end)

T.test("a detected mod is told about, not delegated to", function()
	-- Auto Loot Bots cannot hand a bot to something with no on_suspend callback and
	-- no heartbeat: there would be no way to get the bot back. Detection informs;
	-- only registration delegates.
	local ALB = load()
	ALB.settings = { log_level = 3 }
	ALB.logger:configure()
	_G.BLT = { Mods = { Mods = function()
		return { { GetName = function() return "Better Bots" end } }
	end } }
	mock.clear_log()
	ALB.provider_detect:run()
	local points_at_docs = false
	for _, line in ipairs(mock.log_lines()) do
		if line:find("COMBAT%-API") then points_at_docs = true end
	end
	T.truthy(points_at_docs, "the log should tell an author how to register properly")
	_G.BLT = nil
end)
