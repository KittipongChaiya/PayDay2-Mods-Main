-- controller.lua -- the single tick that drives everything.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(open, criminals)
	mock.install_engine({
		groupai = {
			whisper_mode = not open,
			enemy_weapons_hot = open and true or false,
			criminals = criminals or {},
		},
	})
	local ns = mock.fresh()
	for _, m in ipairs({
		"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
		"core/profiles.lua", "core/budget.lua", "core/blackboard.lua",
		"gate.lua", "patch/apply.lua",
		"world/geometry.lua", "world/roster.lua", "world/threats.lua",
		"analysis/threat_score.lua", "analysis/target_matrix.lua",
		"command/focus_fire.lua", "command/roles.lua", "command/commander.lua",
		"tactics/priority.lua", "tactics/cadence.lua", "tactics/cover.lua",
	}) do mock.load(m) end
	local Ctl = mock.load("controller.lua")
	Ctl.now = function() return 0 end
	return Ctl, ns
end

-- One bot that has detected one cop.
local function crew_with_contact()
	local cop = mock.attention({ name = "cop1", position = _G.Vector3(500, 0, 0) })
	local bot = mock.criminal({ name = "bot1", detected = { [cop.u_key] = cop } })
	return { [bot.unit:key()] = bot }, bot, cop
end

T.test("a tick with the gate shut writes nothing to the blackboard", function()
	local Ctl, ns = fresh(false, (crew_with_contact()))
	Ctl:update(1, 0.016)
	T.eq(ns.blackboard:count(), 0, "stealth means the thinking layer does not run either")
end)

T.test("a tick with the gate open produces advice", function()
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	T.truthy(ns.blackboard:advice(bot.unit:key(), 1), "the bot has a plan")
end)

T.test("the controller does not think more often than the tick interval", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local first = Ctl:ticks()
	for frame = 1, 10 do Ctl:update(1 + frame * 0.016, 0.016) end
	T.eq(Ctl:ticks(), first, "sixty frames a second must not be sixty plans a second")
end)

T.test("the interval elapsing produces another tick", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	Ctl:update(1 + ns.config:get("tick_interval") + 0.01, 0.016)
	T.eq(Ctl:ticks(), 2)
end)

T.test("a detached budget stops the controller entirely", function()
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	ns.budget._detached = true
	Ctl:update(1, 0.016)
	T.eq(ns.blackboard:count(), 0)
end)

T.test("closing the gate clears the board", function()
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	T.truthy(ns.blackboard:count() > 0)

	mock.groupai():_set_whisper(true)
	Ctl:update(2, 0.016)
	T.eq(ns.blackboard:count(), 0, "a plan made for a firefight must not survive into stealth")
end)

T.test("advice carries an expiry longer than the tick interval", function()
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local advice = ns.blackboard:advice(bot.unit:key(), 1)
	T.truthy(advice.until_t > 1 + ns.config:get("tick_interval"),
		"advice must outlive the gap to the next tick, or the wrappers see nothing between ticks")
end)

T.test("a bot that leaves the crew has its advice pruned", function()
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local key = bot.unit:key()
	T.truthy(ns.blackboard:advice(key, 1))

	mock.groupai()._criminals = {}
	Ctl:update(1 + ns.config:get("tick_interval") + 0.01, 0.016)
	T.eq(ns.blackboard:advice(key, 1.3), nil, "records must not accumulate over a heist")
end)

T.test("the tick is measured against the budget", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	T.truthy(ns.budget:report().samples > 0, "an unmeasured tick cannot shed anything")
end)

T.test("an error inside the tick does not escape into the engine", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	ns.commander.plan = function() error("boom") end
	T.truthy(pcall(function() Ctl:update(1, 0.016) end),
		"an exception here would land inside GameSetup:update and crash the heist")
end)

T.test("a failing tick still closes its budget sample", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	ns.commander.plan = function() error("boom") end
	Ctl:update(1, 0.016)
	Ctl:update(1 + ns.config:get("tick_interval") + 0.01, 0.016)
	T.truthy(ns.budget._tick_start == nil, "a leaked begin_tick would poison every later sample")
end)

T.test("reset clears the board and the tick count", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	Ctl:reset()
	T.eq(Ctl:ticks(), 0)
	T.eq(ns.blackboard:count(), 0)
end)

T.test("attaching subscribes the patch layer to the first alarm", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(false, criminals)
	Ctl:attach()
	T.falsy(ns.patch:installed())
	mock.groupai():_go_loud()
	T.truthy(ns.patch:installed(), "the alarm is what installs the patches")
end)

T.test("the plan is reportable", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local report = Ctl:report()
	T.eq(report.bots, 1)
	T.eq(report.threats, 1)
	T.truthy(report.gate_open)
end)

T.test("advice stays live through a shed tick", function()
	-- The regression that shipped: a shed tick re-published the retained plan
	-- with `ttl = advice.until_t - t`, an absolute expiry from the tick that
	-- built it. Two shed ticks later every bot silently reverted to vanilla --
	-- during exactly the assault wave that caused the shed.
	local criminals, bot = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	local interval = ns.config:get("tick_interval")

	Ctl:update(1, 0.016)
	T.truthy(ns.blackboard:advice(bot.unit:key(), 1), "the first plan lands")

	-- Force the commander to be shed from here on.
	ns.budget.should_run = function(_, stage) return stage ~= "command" end

	local t = 1
	for _ = 1, 6 do
		t = t + interval + 0.001
		Ctl:update(t, 0.016)
		T.truthy(ns.blackboard:advice(bot.unit:key(), t),
			"advice expired during the shed at t=" .. string.format("%.3f", t))
	end
end)

T.test("a shed tick reuses the previous threat picture rather than re-perceiving", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local first = Ctl:report().threats

	ns.budget.should_run = function(_, stage) return stage ~= "threats" end
	Ctl:update(1 + ns.config:get("tick_interval") + 0.01, 0.016)
	T.eq(Ctl:report().threats, first, "the cached picture still drives the plan")
end)

T.test("reset puts the engine back", function()
	-- Without this the wrappers survive into the main menu and through the whole
	-- of the next heist's stealth phase.
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	local before = mock.fingerprint()
	ns.patch:install()
	T.falsy(mock.fingerprints_equal(before, mock.fingerprint()))

	Ctl:reset()
	T.truthy(mock.fingerprints_equal(before, mock.fingerprint()),
		"a new heist must start from a clean engine")
	T.falsy(ns.patch:installed())
end)

T.test("reset clears the error counters", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	ns.util.try("scratch", function() error("boom") end)
	T.eq(ns.util.error_count("scratch"), 1)
	Ctl:reset()
	T.eq(ns.util.error_count("scratch"), 0,
		"a transient fault in heist one must not silence that context forever")
end)

T.test("the alarm listener is registered as soon as there is a state to hold it", function()
	-- boot.lua's one attempt happens at heist setup. If it fails -- no group AI
	-- state yet -- nothing else would ever retry, and the gate would only open on
	-- the next tick rather than on the alarm itself.
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	T.falsy(ns.gate:listening())
	Ctl:update(1, 0.016)
	T.truthy(ns.gate:listening(), "the tick picked up what boot could not")
end)

T.test("registering the listener is not retried once it has taken", function()
	local criminals = crew_with_contact()
	local Ctl, ns = fresh(true, criminals)
	Ctl:update(1, 0.016)
	local n = 0
	for _ in pairs(mock.groupai()._listeners) do n = n + 1 end
	Ctl:update(1 + ns.config:get("tick_interval") + 0.01, 0.016)
	local m = 0
	for _ in pairs(mock.groupai()._listeners) do m = m + 1 end
	T.eq(m, n, "a listener per tick would be a leak")
end)
