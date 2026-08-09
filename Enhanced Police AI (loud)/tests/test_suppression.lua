-- Enhanced Police AI :: suppression
--
-- Vanilla rolls its grenade cooldown at a random point inside
-- tweak_data.group_ai.smoke_and_flash_grenade_timeout and spends grenades whenever
-- a push happens to coincide. The mod uses the low end of that same range and
-- times the window to precede an entry. The boundary asserted here is that it
-- never goes under vanilla's own floor -- fast, but never faster than the game
-- itself permits.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh()
	mock.fresh_epa()
	mock.install_engine()
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
	mock.load("core/session.lua")
	mock.load("tactics/suppression.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

local function snap(opts)
	opts = opts or {}
	return {
		t = opts.t or 100,
		grenades = {
			available = opts.available ~= false,
			timer = opts.timer or 0,
			min_interval = opts.min_interval or 25,
		},
	}
end

local function movers(n, opts)
	opts = opts or {}
	local out = {}
	for i = 1, n do
		out[#out + 1] = { id = i, can_suppress = opts.can_suppress ~= false, committing = opts.committing ~= false }
	end
	return out
end

T.test("a committing entry with a grenade-capable squad opens the window", function()
	local EPA = fresh()
	T.truthy(EPA.suppression.decide(snap(), movers(1), EPA.session, EPA.config).open)
end)

T.test("nothing opens the window when nobody is moving", function()
	local EPA = fresh()
	T.falsy(EPA.suppression.decide(snap(), {}, EPA.session, EPA.config).open,
		"grenades support an entry; with no entry there is nothing to support")
end)

T.test("a squad that carries no grenades cannot open the window", function()
	local EPA = fresh()
	T.falsy(EPA.suppression.decide(snap(), movers(2, { can_suppress = false }), EPA.session, EPA.config).open)
end)

T.test("a squad moving but not committing this cycle does not open the window", function()
	local EPA = fresh()
	T.falsy(EPA.suppression.decide(snap(), movers(1, { committing = false }), EPA.session, EPA.config).open,
		"the window is timed to the entry, not to the intent")
end)

T.test("the window never re-opens faster than vanilla's own floor", function()
	local EPA = fresh()
	local S = EPA.session

	local first = EPA.suppression.decide(snap({ t = 100 }), movers(1), S, EPA.config)
	T.truthy(first.open)
	S.grenade_window_t = 100

	for _, t in ipairs({ 101, 110, 124 }) do
		T.falsy(EPA.suppression.decide(snap({ t = t }), movers(1), S, EPA.config).open,
			"a window " .. (t - 100) .. "s after the last one is under the 25s floor")
	end

	T.truthy(EPA.suppression.decide(snap({ t = 125 }), movers(1), S, EPA.config).open,
		"exactly at the floor it may open again")
end)

T.test("the floor comes from the game's own tweak value, not a constant", function()
	local EPA = fresh()
	EPA.session.grenade_window_t = 100

	T.falsy(EPA.suppression.decide(snap({ t = 150, min_interval = 60 }), movers(1),
		EPA.session, EPA.config).open, "a game with a 60s floor is respected")
	T.truthy(EPA.suppression.decide(snap({ t = 150, min_interval = 10 }), movers(1),
		EPA.session, EPA.config).open, "and so is a game with a 10s one")
end)

T.test("the decision reports the earliest the window may next open", function()
	local EPA = fresh()
	local result = EPA.suppression.decide(snap({ t = 100, min_interval = 25 }), movers(1),
		EPA.session, EPA.config)

	T.eq(result.earliest_next, 125, "the writer uses this to re-arm vanilla's timer")
end)

T.test("suppression respects the vanilla availability flag", function()
	local EPA = fresh()
	T.falsy(EPA.suppression.decide(snap({ available = false }), movers(1), EPA.session, EPA.config).open,
		"if vanilla says grenades are not available, they are not available")
end)

T.test("suppression is off when the subsystem is switched off", function()
	local EPA = fresh()
	EPA.config.set("suppression", false)
	T.falsy(EPA.suppression.decide(snap(), movers(1), EPA.session, EPA.config).open)
end)

T.test("a malformed input is a closed window, not a crash", function()
	local EPA = fresh()
	T.falsy(EPA.suppression.decide(nil, nil, EPA.session, EPA.config).open)
	T.falsy(EPA.suppression.decide({}, movers(1), EPA.session, EPA.config).open)
end)

T.test("deciding does not mutate the session or the snapshot", function()
	local EPA = fresh()
	local s, m = snap(), movers(1)
	local before_s, before_m = mock.deep_copy(s), mock.deep_copy(m)

	EPA.suppression.decide(s, m, EPA.session, EPA.config)

	T.deep_eq(s, before_s, "the decision is pure; the writer records the window")
	T.deep_eq(m, before_m)
end)
