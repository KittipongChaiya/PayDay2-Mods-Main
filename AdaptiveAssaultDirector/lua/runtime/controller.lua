-- Adaptive Assault Director :: orchestration. Budgeted tick runs the pipeline
-- snapshot -> tension -> levers and caches the result; hooks only ever read
-- the cache via CT.multipliers().

local AAD = _G.AdaptiveAssaultDirector
local CT = {}
AAD.controller = CT

function CT.init(deps)
	CT._d = deps
	CT._tension_state = deps.tension.new()
	CT._mults = deps.levers.NEUTRAL
	CT._last_tick_t = nil
	CT._dormancy_logged = false
end

-- Host-ness is evaluated live when the deps provide is_host_fn (the game
-- loads this once per process, so a frozen flag would stick with whatever
-- the FIRST heist was); headless tests may still pin session.is_host.
local function is_host(d)
	if d.is_host_fn then
		return d.is_host_fn()
	end

	return d.session.is_host
end

local function active(d)
	return d and d.config.get("enabled") and d.session.started
		and is_host(d) and not d.session.dormant
end

function CT.multipliers()
	local d = CT._d

	if not active(d) then
		return d and d.levers.NEUTRAL or { force = 1, force_pool = 1, sustain = 1, break_len = 1 }
	end

	return CT._mults
end

-- Which gate is holding the director off, in the order active() applies them.
-- Named rather than boolean because "inactive" is exactly the unhelpful answer
-- a player reporting "it does nothing" already has.
local function gate(d)
	if not d then
		return "uninitialised"
	elseif not d.config.get("enabled") then
		return "disabled"
	elseif not d.session.started then
		return "not_started"
	elseif not is_host(d) then
		return "not_host"
	elseif d.session.dormant then
		return "dormant"
	end

	return "ok"
end

-- The live diagnosis, for lua/selftest.lua. Reads CT.multipliers() -- the same
-- call the hooks make -- rather than recomputing, so a report can never
-- describe something other than what the game is actually being handed.
function CT.diagnostics()
	local d = CT._d
	local s = CT._tension_state
	local m = CT.multipliers()

	return {
		version = AAD.version,
		gate = gate(d),
		active = active(d) and true or false,
		score = s and s.score or nil,
		zone = s and s.zone or nil,
		components = s and s.components or nil,
		-- A copy. CT.multipliers() hands back the shared NEUTRAL constant on
		-- every inactive path (levers.lua:12-15) and the diagnostic report is
		-- not allowed to be the thing that corrupts it.
		multipliers = {
			force = m.force,
			force_pool = m.force_pool,
			sustain = m.sustain,
			break_len = m.break_len,
		},
		last_tick_t = CT._last_tick_t,
		budget_overruns = d and d.budget and d.budget.overruns or 0,
		strength = d and d.config.get("strength") or nil,
		band_lo = d and d.config.get("band_lo") or nil,
		band_hi = d and d.config.get("band_hi") or nil,
	}
end

function CT.notify_assault_begin()
	local d = CT._d

	if d then
		d.session.dormant = false
		CT._dormancy_logged = false
	end
end

function CT.tick(t, dt)
	local d = CT._d

	if not active(d) then
		return
	end

	-- A backwards clock means the game timer restarted (new heist): the
	-- stale timestamp would otherwise silently stall ticking, and the old
	-- heist's tension state (players_peak especially, which is monotonic)
	-- would leak phantom pressure into the new one.
	if CT._last_tick_t and t < CT._last_tick_t then
		CT._last_tick_t = nil
		CT._tension_state = d.tension.new()
		CT._mults = d.levers.NEUTRAL
	end

	if CT._last_tick_t and t - CT._last_tick_t < d.config.get("tick_interval") then
		return
	end

	local interval = CT._last_tick_t and t - CT._last_tick_t or dt
	CT._last_tick_t = t

	d.budget.run(function()
		local signals = d.snapshot.collect(d.managers)

		if not signals then
			d.session.dormant = true

			if not CT._dormancy_logged then
				CT._dormancy_logged = true
				d.log.info("snapshot failed; dormant until the next assault")
			end

			return
		end

		CT._tension_state = d.tension.update(CT._tension_state, signals, interval, d.config)
		CT._mults = d.levers.multipliers(
			d.tension.score(CT._tension_state),
			d.tension.zone(CT._tension_state),
			d.config)
	end)
end

-- Reads config through the module namespace, not CT._d: the menu can toggle
-- the mod from the main menu before any heist has run CT.init.
function CT.set_enabled(on)
	AAD.config.set("enabled", on and true or false)

	if not on and AAD.hooks and AAD.hooks.restore_tweaks then
		AAD.hooks.restore_tweaks()
	end
end
