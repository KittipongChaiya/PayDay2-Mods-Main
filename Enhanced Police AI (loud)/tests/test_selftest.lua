-- Enhanced Police AI :: the in-game self test
--
-- The answer to "is this thing running, and if not why not". It has to be safe to
-- call at any moment, including mid-assault, so it must not change anything --
-- including the gate state it reports on.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local root = _G.__EPA_ROOT

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	_G.ModPath = root .. "/"
	dofile(root .. "/lua/init.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

T.test("the self test reports a healthy install", function()
	local EPA = fresh()
	local report, text = EPA.selftest()

	T.truthy(report.ok, "problems reported: " .. table.concat(report.problems, "; "))
	T.eq(report.version, EPA.VERSION)
	T.eq(report.modules_failed, 0)
	T.eq(type(text), "string")
	T.truthy(text:find("Enhanced Police AI", 1, true))
end)

T.test("it reports dormancy and the reason for it", function()
	local EPA = fresh()
	local report = EPA.selftest()

	T.falsy(report.active, "outside a heist the mod is dormant")
	T.truthy(report.gate_reason, "and says why")
end)

T.test("it evaluates the live gate without changing it", function()
	local EPA = fresh()
	local class = mock.besiege_class()
	_G.managers = {
		groupai = { state = function() return mock.besiege_state(class, { phase = "anticipation" }) end },
	}
	EPA.session.active = true
	EPA.session.gate_reason = "assault sustain"

	local report = EPA.selftest()

	T.falsy(report.gate_open, "the live gate is shut during anticipation")
	T.eq(EPA.session.active, true, "but the session state was left exactly as it was")
	T.eq(EPA.session.gate_reason, "assault sustain")
end)

T.test("it reports a blown fuse as a problem", function()
	local EPA = fresh()
	for _ = 1, EPA.session.FAULT_LIMIT do EPA.session.note_fault("shaping") end

	local report = EPA.selftest()

	T.falsy(report.ok)
	T.contains(report.fused, "shaping")
	T.truthy(#report.problems > 0)
end)

T.test("it reports units left shaped while dormant as a problem", function()
	local EPA = fresh()
	local shared = { "ranged_fire", "flank" }
	local cop = mock.cop("a", { rank = 1, tactics = shared, tactics_map = { ranged_fire = true, flank = true } })
	EPA.tactics_map.deny(cop, { "flank" }, EPA.session)

	local report = EPA.selftest()

	T.falsy(report.ok, "a dormant mod holding edits is exactly the leak I8 guards")
	T.eq(report.units_edited, 1)
end)

T.test("it detects global pollution", function()
	local EPA = fresh()
	_G.util = {}

	local report = EPA.selftest()

	T.falsy(report.ok)
	T.contains(report.stray_globals, "util")
	_G.util = nil
end)

T.test("it is safe to call with no heist running at all", function()
	local EPA = fresh()
	_G.managers = {}

	local ok, report = pcall(EPA.selftest)

	T.truthy(ok)
	T.truthy(report.gate_reason:find("heist", 1, true) or report.gate_reason:find("director", 1, true))
end)

T.test("the formatted report is readable and complete", function()
	local EPA = fresh()
	local _, text = EPA.selftest()

	for _, needle in ipairs({ "modules", "hooks", "settings", "state", "assault", "edits" }) do
		T.truthy(text:find(needle, 1, true), "the report mentions " .. needle)
	end
end)
