-- Adaptive Assault Director :: whole-heist scenario bench.
--
-- test_integration.lua proves ONE transition is right. This file drives many
-- assault cycles through the real hooks and asks the questions that only show
-- up over a session: does the director come back to vanilla when the crew
-- recovers, does it settle instead of oscillating, does anything drift or leak
-- across a dozen scale/restore cycles.
--
-- These are the properties a live tuning pass would be watching for, made
-- checkable without the game. They are deliberately about SHAPE, not about
-- specific constants -- retuning must not have to rewrite this file.

local mock = _G.__AAD_mock
local T = _G.__AAD_T

local MODULES = {
	"core/util.lua", "core/log.lua", "config.lua",
	"core/budget.lua", "core/session.lua",
	"director/tension.lua", "director/levers.lua", "director/snapshot.lua",
	"runtime/controller.lua", "runtime/hooks.lua", "selftest.lua",
}

local ASSAULT_SECONDS = 120
local STEP = 0.5
local DIFFICULTY = 3

-- Runs `assaults` full assault cycles. `condition(assault_index, t)` returns
-- the crew's state at that moment; the mock's manager tables are mutated in
-- place, exactly as the engine's own state changes under a running session.
--
-- Returns one record per assault: the force vanilla committed before the
-- director touched it, the force actually committed, the break that followed,
-- and the director's own view of the world at that instant.
local function heist(opts)
	local AAD = mock.fresh_aad()
	mock.load_all(MODULES)
	AAD.log.set_sink(function() end)
	AAD.version = "test"

	local C = AAD.config
	C.reset()
	C.set("strength", opts.strength or 1)

	local m_opts = { players = {}, alive = 4, kills = 0, enemies = { {}, {}, {}, {}, {} } }
	local managers = mock.make_managers(m_opts)
	local state = managers.groupai:state()

	local session = AAD.session.new()
	AAD.session.start(session, true)
	AAD.controller.init({
		config = C, snapshot = AAD.snapshot, tension = AAD.tension,
		levers = AAD.levers, session = session,
		budget = AAD.budget.new(1, function() return 0 end),
		managers = managers, log = AAD.log,
	})

	local Besiege = mock.besiege_class()
	AAD.hooks.install({ Hooks = mock.make_hooks(), GroupAIStateBesiege = Besiege })

	local b = Besiege.new(DIFFICULTY)
	local vanilla_force = b:_get_difficulty_dependent_value(b._tweak_data.assault.force)
	local vanilla_break = b:_get_difficulty_dependent_value(b._tweak_data.assault.delay)
	local pool_before = {}

	for i, v in ipairs(b._tweak_data.assault.force_pool) do
		pool_before[i] = v
	end

	local function set_crew(c)
		local players = m_opts.players

		for i = #players, 1, -1 do
			players[i] = nil
		end

		for i = 1, c.players do
			players[i] = mock.make_player(c.health)
		end

		m_opts.alive = c.players
		m_opts.kills = c.kills or 0
		state._downs_during_assault = c.downs or 0
	end

	local t = 0
	local records = {}

	for a = 1, opts.assaults do
		set_crew(opts.condition(a, t))

		b:update(t, STEP)
		b:_begin_assault_task()

		local committed = b._task_data.assault.force
		local d = AAD.controller.diagnostics()

		local assault_end = t + ASSAULT_SECONDS

		while t < assault_end do
			t = t + STEP
			set_crew(opts.condition(a, t))
			b:update(t, STEP)
			b:_upd_assault_task()
		end

		-- Force the fade -> regroup -> break path the same way the engine
		-- reaches it when the pool runs dry.
		b._task_data.assault.phase = "fade"
		b._task_data.assault.phase_end_t = 0
		t = t + STEP
		b:update(t, STEP)
		b:_upd_assault_task()
		b:_end_regroup_task()

		local break_len = b._task_data.assault.next_dispatch_t - t

		records[a] = {
			force = committed,
			break_len = break_len,
			score = d.score,
			zone = d.zone,
		}

		t = t + break_len
	end

	local pool_after = b._tweak_data.assault.force_pool

	return {
		records = records,
		vanilla_force = vanilla_force,
		vanilla_break = vanilla_break,
		pool_before = pool_before,
		pool_after = pool_after,
		bounds = C.get("bounds"),
	}
end

local function zone_flips(records)
	local flips, prev = 0, nil

	for _, r in ipairs(records) do
		if prev and r.zone ~= prev then
			flips = flips + 1
		end

		prev = r.zone
	end

	return flips
end

-- Crew conditions, as functions of (assault index, absolute time).
local function drowning(a, t)
	return { players = 2, health = 0.15, downs = math.floor(t / 20), kills = 0 }
end

local function average(a, t)
	return { players = 4, health = 0.85, downs = 0, kills = math.floor(t * 0.35) }
end

local function stomping(a, t)
	return { players = 4, health = 1, downs = 0, kills = math.floor(t * 2) }
end

T.test("scenario: a crew that recovers is handed vanilla again, not left on easy", function()
	local h = heist({
		assaults = 8,
		condition = function(a, t)
			if a <= 3 then
				return drowning(a, t)
			end

			return average(a, t)
		end,
	})

	local first = h.records[1]
	local worst = h.records[3]
	local last = h.records[8]

	T.lt(worst.force, first.force, "the director never actually eased off; the test proves nothing")
	T.eq(last.force, h.vanilla_force, "the director stayed on easy after the crew recovered")
	T.near(last.break_len, h.vanilla_break, 1e-6, "breaks never came back to vanilla")
	T.eq(last.zone, "neutral", "the zone never returned to neutral")
end)

T.test("scenario: a steady crew settles instead of oscillating", function()
	for _, c in ipairs({ { name = "drowning", fn = drowning },
		{ name = "average", fn = average },
		{ name = "stomping", fn = stomping } }) do
		local h = heist({ assaults = 10, condition = c.fn })

		-- Hysteresis exists precisely so a steady crew does not flap between
		-- zones assault after assault. One settling transition is expected;
		-- repeated flipping is the bug this catches.
		T.lte(zone_flips(h.records), 1,
			"zone oscillated under a steady " .. c.name .. " crew")
	end
end)

T.test("scenario: nothing drifts or compounds across a dozen assaults", function()
	-- A deliberately violent condition: the crew swings between drowning and
	-- stomping every assault, so every scale/restore path runs repeatedly.
	local h = heist({
		assaults = 12,
		condition = function(a, t)
			if a % 2 == 0 then
				return stomping(a, t)
			end

			return drowning(a, t)
		end,
	})

	local b = h.bounds
	local force_lo = math.ceil(h.vanilla_force * b.force_lo)
	local force_hi = math.ceil(h.vanilla_force * b.force_hi)

	for i, r in ipairs(h.records) do
		T.lte(force_lo, r.force, "assault " .. i .. " force below the envelope")
		T.lte(r.force, force_hi, "assault " .. i .. " force above the envelope -- compounding?")
		T.lte(h.vanilla_break * b.break_lo - 1e-9, r.break_len, "assault " .. i .. " break below the envelope")
		T.lte(r.break_len, h.vanilla_break * b.break_hi + 1e-9, "assault " .. i .. " break above the envelope")
	end
end)

T.test("scenario: the shared force_pool tweak is left exactly as vanilla had it", function()
	local h = heist({
		assaults = 12,
		condition = function(a, t)
			if a % 2 == 0 then
				return stomping(a, t)
			end

			return drowning(a, t)
		end,
	})

	-- force_pool is SHARED tweak data. Twelve scale/restore cycles must leave
	-- it byte-identical, or the mod has permanently altered another mod's --
	-- and vanilla's -- view of the game.
	T.eq(#h.pool_after, #h.pool_before, "the pool table changed length")

	for i, v in ipairs(h.pool_before) do
		T.eq(h.pool_after[i], v, "force_pool[" .. i .. "] was not restored")
	end
end)

T.test("scenario: a wipe-and-revive arc eases then comes back", function()
	-- Four players, down to one, back to four.
	local h = heist({
		assaults = 9,
		condition = function(a, t)
			if a <= 3 then
				return average(a, t)
			elseif a <= 6 then
				return { players = 1, health = 0.1, downs = math.floor(t / 15), kills = 0 }
			end

			return average(a, t)
		end,
	})

	T.eq(h.records[1].force, h.vanilla_force, "an average opening should be vanilla")
	T.lt(h.records[6].force, h.vanilla_force, "a wiping crew was not eased")
	T.eq(h.records[9].force, h.vanilla_force, "the director did not recover after the crew did")
end)

T.test("scenario: strength 0 leaves an entire heist byte-identical to vanilla", function()
	local h = heist({
		assaults = 10,
		strength = 0,
		condition = function(a, t)
			if a % 2 == 0 then
				return stomping(a, t)
			end

			return drowning(a, t)
		end,
	})

	for i, r in ipairs(h.records) do
		T.eq(r.force, h.vanilla_force, "assault " .. i .. " force moved at strength 0")
		T.near(r.break_len, h.vanilla_break, 1e-9, "assault " .. i .. " break moved at strength 0")
	end

	for i, v in ipairs(h.pool_before) do
		T.eq(h.pool_after[i], v, "force_pool[" .. i .. "] touched at strength 0")
	end
end)
