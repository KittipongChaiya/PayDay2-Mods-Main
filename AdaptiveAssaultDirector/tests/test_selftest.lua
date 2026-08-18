-- Adaptive Assault Director :: diagnostics.
--
-- The report exists to answer the question that actually comes up: "it does
-- not seem to be doing anything." So the tests that matter are the ones that
-- prove the report tells the truth -- that it reads THE live multipliers the
-- hooks read rather than recomputing them, and that it names the specific
-- gate holding the director off rather than just saying "inactive".

local mock = _G.__AAD_mock
local T = _G.__AAD_T

local AAD = mock.fresh_aad()
mock.load_all({
	"core/util.lua", "core/log.lua", "config.lua",
	"core/budget.lua", "core/session.lua",
	"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
	"runtime/controller.lua", "selftest.lua",
})
AAD.version = "test"

local C, CT, SS, B = AAD.config, AAD.controller, AAD.session, AAD.budget

local lines = {}

local function capture()
	lines = {}
	AAD.log.set_level("info")
	AAD.log.set_sink(function(l)
		lines[#lines + 1] = l
	end)
end

local function joined()
	return table.concat(lines, "\n")
end

local function fresh(managers, opts)
	opts = opts or {}
	C.reset()

	local session = SS.new()

	if opts.started ~= false then
		SS.start(session, opts.host ~= false)
	end

	CT.init({
		config = C,
		snapshot = AAD.snapshot,
		tension = AAD.tension,
		levers = AAD.levers,
		session = session,
		budget = B.new(C.get("budget_cap"), function() return 0 end),
		managers = managers,
		log = AAD.log,
	})

	return session
end

-- A crew that is plainly drowning: two of four down, the survivors hurt, and
-- downs on the board. Enough to push the score out of the band.
local function drowning()
	return mock.make_managers({
		players = { mock.make_player(0.15), mock.make_player(0.2) },
		downs = 6,
		alive = 2,
		kills = 0,
		enemies = { {}, {}, {}, {} },
	})
end

local function drive(managers, seconds)
	local t = 0

	while t < seconds do
		t = t + 1
		CT.tick(t, 1)
	end
end

T.test("diagnostics: reports the exact multipliers the hooks will read", function()
	capture()
	fresh(drowning())
	drive(nil, 120)

	local d = CT.diagnostics()
	local live = CT.multipliers()

	T.eq(d.multipliers.force, live.force, "force disagrees with the live value")
	T.eq(d.multipliers.force_pool, live.force_pool, "pool disagrees with the live value")
	T.eq(d.multipliers.sustain, live.sustain, "sustain disagrees with the live value")
	T.eq(d.multipliers.break_len, live.break_len, "break disagrees with the live value")

	-- The crew is drowning, so this must be a real adaptation, not a report
	-- that happens to agree because nothing is happening.
	T.lt(live.force, 1, "the scenario did not actually adapt; the test proves nothing")
end)

T.test("diagnostics: the reported multipliers are a copy, never the shared NEUTRAL", function()
	capture()
	fresh(drowning(), { host = false })

	local d = CT.diagnostics()
	d.multipliers.force = 99

	T.eq(AAD.levers.NEUTRAL.force, 1, "diagnostics handed out the shared NEUTRAL table")
	T.eq(CT.multipliers().force, 1, "the live multipliers were corrupted by the report")
end)

T.test("diagnostics: names the gate that is holding the director off", function()
	capture()

	fresh(drowning())
	T.eq(CT.diagnostics().gate, "ok", "an active director should report ok")
	T.truthy(CT.diagnostics().active)

	local s = fresh(drowning())
	C.set("enabled", false)
	T.eq(CT.diagnostics().gate, "disabled")
	T.falsy(CT.diagnostics().active)

	s = fresh(drowning(), { started = false })
	T.eq(CT.diagnostics().gate, "not_started")

	s = fresh(drowning(), { host = false })
	T.eq(CT.diagnostics().gate, "not_host")

	s = fresh(drowning())
	s.dormant = true
	T.eq(CT.diagnostics().gate, "dormant")
end)

T.test("diagnostics: dormancy is reported before the director has ever ticked", function()
	capture()
	local s = fresh(nil) -- no managers at all: the snapshot cannot succeed
	drive(nil, 5)

	T.truthy(s.dormant, "a failed snapshot should have gone dormant")
	T.eq(CT.diagnostics().gate, "dormant")
end)

T.test("diagnostics: exposes the four pressure components behind the score", function()
	capture()

	-- The downs signal is a DELTA on the engine's per-assault counter, so a
	-- standing count never registers -- the crew has to go down during the
	-- run for downs pressure to exist at all.
	local managers = drowning()
	local state = managers.groupai:state()
	fresh(managers)

	for t = 1, 120 do
		if t % 20 == 0 then
			state._downs_during_assault = state._downs_during_assault + 1
		end

		CT.tick(t, 1)
	end

	local c = CT.diagnostics().components

	T.truthy(c, "components missing from the report")
	T.lt(0, c.health, "hurt crew should show health pressure")
	T.lt(0, c.downs, "downs on the board should show downs pressure")
	T.lte(0, c.custody)
	T.lte(0, c.dominance)
	T.lte(c.pressure, 1)
end)

T.test("diagnostics: survives being asked before init, from the main menu", function()
	capture()
	CT._d = nil

	local d = CT.diagnostics()

	T.eq(d.gate, "uninitialised")
	T.falsy(d.active)
	T.eq(d.multipliers.force, 1, "an uninitialised director must still report vanilla")
	T.eq(d.multipliers.break_len, 1)
end)

T.test("diagnostics: counts budget overruns so a perf complaint has a number", function()
	capture()
	C.reset()

	-- A clock that advances on every read, so the tick body always appears to
	-- blow the 2 ms cap.
	local now = 0
	local clock = function()
		now = now + 0.5

		return now
	end

	local session = SS.new()
	SS.start(session, true)
	CT.init({
		config = C,
		snapshot = AAD.snapshot,
		tension = AAD.tension,
		levers = AAD.levers,
		session = session,
		budget = B.new(0.002, clock),
		managers = drowning(),
		log = AAD.log,
	})

	CT.tick(1, 1)

	T.lt(0, CT.diagnostics().budget_overruns, "an overrun should be visible in the report")
end)

T.test("selftest: report writes a readable block and returns the diagnosis", function()
	capture()
	fresh(drowning())
	drive(nil, 120)

	local d = AAD.selftest.report()

	T.truthy(d, "report() should return the diagnosis it printed")
	T.lt(0, #lines, "report() wrote nothing")

	local out = joined()

	for _, want in ipairs({ "Adaptive Assault Director", "score", "zone", "force", "break" }) do
		T.truthy(out:lower():find(want:lower(), 1, true), "report is missing: " .. want)
	end
end)

T.test("selftest: the report is not swallowed by the log level", function()
	capture()
	AAD.log.set_level("off")
	fresh(drowning())

	AAD.selftest.report()
	AAD.log.set_level("info")

	T.lt(0, #lines, "an on-demand report must print even at log level off")
end)

T.test("selftest: report never throws, whatever the engine looks like", function()
	capture()

	CT._d = nil
	local ok1 = pcall(AAD.selftest.report)
	T.truthy(ok1, "report threw with no controller deps")

	fresh(nil)
	local ok2 = pcall(AAD.selftest.report)
	T.truthy(ok2, "report threw with no managers")

	fresh(mock.make_managers({}))
	local ok3 = pcall(AAD.selftest.report)
	T.truthy(ok3, "report threw on an empty-but-valid session")
end)
