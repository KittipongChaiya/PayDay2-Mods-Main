-- Auto Loot Bots :: combat-AI detection (v5.7)
--
-- "Automatically detect whether a compatible combat mod is present" turns out to
-- be two very different questions, and conflating them is how a compatibility
-- layer becomes unpredictable.
--
--   1. IS SOMETHING REGISTERED? Authoritative. A mod that called
--      register_provider has told us exactly what it owns, and can be handed a bot
--      because it has an on_suspend to give it back through and a heartbeat to
--      prove it is still there. This is the only path to delegation.
--
--   2. IS SOMETHING INSTALLED? A guess. A folder in mods/ or a global symbol tells
--      us a mod exists, not what it does and certainly not how to talk to it. It
--      earns a log line, and at most it lets a DEPRECATED behaviour step quietly
--      aside so two mods are not visibly arguing over the same idle bot.
--
-- The distinction is the whole design. Delegation requires a contract; detection
-- without one buys awareness and nothing more. A layer that guessed its way into
-- handing over control would have no way to take it back.
--
-- DETECTION NEVER DISABLES SURVIVAL. The strongest outcome available here is
-- withdrawing `assist` and `escort`, which are deprecated and off by default. It
-- cannot touch retreating or regrouping, because those keep bots alive and a mod
-- list is not good enough evidence to switch them off. detect_db.WITHDRAWABLE
-- states that as data and a test enforces it.
--
-- Every probe is guarded: a mod list that cannot be read yields no findings, never
-- an error.

local ALB = _G.AutoLootBots

ALB.provider_detect = ALB.provider_detect or {}
local DT = ALB.provider_detect

DT._findings = DT._findings or {}
DT._reported = DT._reported or false

--============================================================================
-- pure classification (headless-testable)
--============================================================================

-- Match a mod list against the database. `present` is a set of names, `globals` a
-- set of global symbol names; both come from the guarded probes below.
function DT.classify(entries, present, globals)
	local out = {}
	for i = 1, #(entries or {}) do
		local e = entries[i]
		local found = false
		if e.kind == "global" then
			found = (globals or {})[e.id] and true or false
		else
			found = (present or {})[e.id] and true or false
		end
		if found then
			out[#out + 1] = {
				id = e.id, label = e.label, kind = e.kind,
				overlap = e.overlap or {}, note = e.note,
			}
		end
	end
	table.sort(out, function(a, b) return a.id < b.id end)
	return out
end

-- Which capabilities should Auto Loot Bots quietly stop serving because a
-- detected mod is likely to be doing them too?
--
-- The intersection of what the findings overlap with and what is withdrawable at
-- all. `withdrawable` is passed in rather than read from the database, so the cap
-- is visible at the call site and a test can prove it holds for every possible
-- database entry rather than only the shipped ones.
function DT.withdrawn(findings, withdrawable)
	local out = {}
	for i = 1, #(findings or {}) do
		for _, cap in ipairs(findings[i].overlap or {}) do
			if (withdrawable or {})[cap] then out[cap] = true end
		end
	end
	return out
end

--============================================================================
-- probes (guarded; an unreadable environment yields nothing)
--============================================================================

-- Installed BLT mods, as a set of folder names. SuperBLT exposes this differently
-- across builds, so several shapes are tried and any failure is simply no answer.
function DT._installed_mods()
	local out = {}
	local blt = rawget(_G, "BLT")
	if not blt then return out end
	local ok = pcall(function()
		local mods = blt.Mods and blt.Mods:Mods()
		if type(mods) ~= "table" then return end
		for _, mod in pairs(mods) do
			local name = nil
			if type(mod) == "table" then
				if type(mod.GetName) == "function" then name = mod:GetName() end
				if not name and type(mod.GetId) == "function" then name = mod:GetId() end
			end
			if type(name) == "string" then out[name] = true end
		end
	end)
	if not ok then return {} end
	return out
end

-- Global symbols named by "global"-kind entries. Only the names the database asks
-- about are looked at -- walking _G would be both slow and a licence to guess.
function DT._globals(entries)
	local out = {}
	for i = 1, #(entries or {}) do
		local e = entries[i]
		if e.kind == "global" then
			local ok, value = pcall(function() return rawget(_G, e.id) end)
			if ok and value ~= nil then out[e.id] = true end
		end
	end
	return out
end

--============================================================================
-- the run
--============================================================================

-- Scan once and remember the result. Called on heist activation, after the
-- capability probes, when every mod that is going to load has loaded.
function DT:run()
	local DB = ALB.provider_detect_db
	if not DB then
		self._findings = {}
		return self._findings
	end
	local entries = DB.ENTRIES or {}
	local ok, findings = pcall(function()
		return DT.classify(entries, DT._installed_mods(), DT._globals(entries))
	end)
	self._findings = (ok and findings) or {}
	self:_report()
	return self._findings
end

-- Say what was found, once per session. A player whose bots behave unexpectedly
-- should be able to see in the log that another AI mod is installed, without
-- having to be told to look for it.
function DT:_report()
	if self._reported then return end
	self._reported = true
	if #self._findings == 0 then return end
	for i = 1, #self._findings do
		local f = self._findings[i]
		ALB.logger:info(ALB.logger.SUB.combat, nil,
			"detected AI mod '%s' (%s). It has not registered as a combat provider, " ..
			"so Auto Loot Bots keeps its own survival behaviour -- see docs/COMBAT-API.md",
			tostring(f.label), tostring(f.note))
	end
end

function DT:findings() return self._findings end

-- Should this deprecated capability step aside because of a detected mod?
--
-- Always false for anything not in the database's withdrawable set, whatever an
-- entry claims to overlap with. That is the cap, enforced here rather than trusted
-- to the data.
function DT:withdraws(capability)
	local DB = ALB.provider_detect_db
	if not DB then return false end
	if not (DB.WITHDRAWABLE or {})[capability] then return false end
	local set = DT.withdrawn(self._findings, DB.WITHDRAWABLE)
	return set[capability] and true or false
end

function DT:reset()
	self._findings = {}
	self._reported = false
end

function DT:describe()
	if #self._findings == 0 then return "no other AI mods detected" end
	local names = {}
	for i = 1, #self._findings do names[i] = self._findings[i].label end
	return table.concat(names, ", ")
end

return DT
