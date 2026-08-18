-- Adaptive Assault Director :: the tension model. Pure: no engine access, no
-- os/math.random; update() returns a NEW state table.
--
-- Score polarity: 0.5 on target, above = crew struggling (over-tension),
-- below = crew dominant (under-tension).

local AAD = _G.AdaptiveAssaultDirector
local U = AAD.util
local TN = {}
AAD.tension = TN

function TN.new()
	return {
		score = 0.5,
		zone = "neutral",
		recent_downs = 0,
		downs_seen = nil,
		kill_rate = 0,
		kills_seen = nil,
		players_peak = 0,
		components = { downs = 0, custody = 0, health = 0, dominance = 0, pressure = 0.5 },
	}
end

local function copy(state)
	local s = {}

	for k, v in pairs(state) do
		s[k] = v
	end

	return s
end

function TN.update(state, signals, dt, config)
	local s = copy(state)

	-- Recent downs, exponentially decayed. The engine counter is per-assault
	-- and resets to 0; a negative delta is a reset, not a recovery.
	local seen = s.downs_seen or signals.downs
	local delta = signals.downs - seen

	if delta < 0 then
		delta = signals.downs
	end

	s.recent_downs = s.recent_downs * math.exp(-dt / config.get("downs_window")) + delta
	s.downs_seen = signals.downs

	-- Kill rate: EMA of the instantaneous kills/second.
	local kseen = s.kills_seen or signals.kills
	local kdelta = math.max(0, signals.kills - kseen)
	s.kills_seen = signals.kills

	local inst = dt > 0 and kdelta / dt or 0
	local ka = 1 - math.exp(-dt / config.get("kill_rate_window"))
	s.kill_rate = s.kill_rate + ka * (inst - s.kill_rate)

	-- Pressure components, each in [0,1] where 1 = crew drowning.
	s.players_peak = math.max(s.players_peak, signals.alive_players)

	local p_downs = U.clamp(s.recent_downs / config.get("downs_saturation"), 0, 1)
	local p_custody = s.players_peak > 0
		and (s.players_peak - signals.alive_players) / s.players_peak or 0
	local p_health = signals.health_avg and (1 - U.clamp(signals.health_avg, 0, 1)) or 0
	local dominance = signals.police > 0
		and U.clamp(s.kill_rate / config.get("kill_rate_saturation"), 0, 1) or 0

	local pressure = U.clamp(0.5
		+ config.get("w_downs") * p_downs
		+ config.get("w_custody") * p_custody
		+ config.get("w_health") * p_health
		- config.get("w_dominance") * dominance, 0, 1)

	-- Recorded, not recomputed later: the diagnostic report shows exactly the
	-- numbers this tick actually used. A fresh table each update, so the state
	-- copy above never aliases a previous tick's components.
	s.components = {
		downs = p_downs,
		custody = p_custody,
		health = p_health,
		dominance = dominance,
		pressure = pressure,
	}

	-- Asymmetric time-based EMA: react fast to things getting worse, slowly
	-- to things getting better.
	local alpha = pressure > s.score and config.get("alpha_ease") or config.get("alpha_ramp")
	s.score = s.score + (1 - math.exp(-alpha * dt)) * (pressure - s.score)

	-- Zone machine with hysteresis: entered at a band edge, released only
	-- after re-crossing the edge by band_margin.
	local lo, hi, margin = config.get("band_lo"), config.get("band_hi"), config.get("band_margin")
	local zone = s.zone

	if zone == "high" then
		if s.score < hi - margin then
			zone = "neutral"
		end
	elseif zone == "low" then
		if s.score > lo + margin then
			zone = "neutral"
		end
	end

	if zone == "neutral" then
		if s.score > hi then
			zone = "high"
		elseif s.score < lo then
			zone = "low"
		end
	end

	s.zone = zone

	return s
end

function TN.score(state)
	return state.score
end

function TN.zone(state)
	return state.zone
end
