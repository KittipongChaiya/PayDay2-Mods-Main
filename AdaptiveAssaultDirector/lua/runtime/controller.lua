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
