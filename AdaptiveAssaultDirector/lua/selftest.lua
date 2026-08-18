-- Adaptive Assault Director :: diagnostics.
--
-- One report, written to the log, answering the question that actually comes
-- up: "it doesn't seem to be doing anything." The three things a player can
-- never see from inside a heist are whether the director is running at all,
-- what it thinks the crew's tension is, and what it did to the numbers -- so
-- those are the three things this prints.
--
-- It reads the controller's live diagnosis, which reads the same
-- CT.multipliers() the hooks read. There is no second copy of the pipeline
-- here, so the report cannot drift from what the game is actually handed.
-- Nothing here runs on a normal frame; it is only gathered when asked for.

local AAD = _G.AdaptiveAssaultDirector
local ST = {}
AAD.selftest = ST

-- Plain sentences, not enum names: this text is read by someone who is trying
-- to work out whether the mod is broken or just correctly staying out of the
-- way, and those two look identical from the inside.
local GATE_TEXT = {
	ok = "running and adapting",
	uninitialised = "not initialised -- no heist has started this session",
	disabled = "switched off in Mod Options",
	not_started = "no heist in progress",
	not_host = "you are a client -- the director only runs on the host",
	dormant = "stood down after unexpected engine state; retries at the next assault",
}

local function n(v, digits)
	if type(v) ~= "number" then
		return "--"
	end

	return string.format("%." .. (digits or 2) .. "f", v)
end

function ST.report()
	local ok, d = pcall(AAD.controller.diagnostics)

	if not ok or type(d) ~= "table" then
		AAD.log.report("diagnostics unavailable: " .. tostring(d))

		return nil
	end

	local out = AAD.log.report

	out("---- Adaptive Assault Director v" .. tostring(d.version) .. " ----")
	out("status      : " .. (GATE_TEXT[d.gate] or tostring(d.gate)))
	out(string.format("tension     : score %s   zone %s   band [%s, %s]",
		n(d.score), tostring(d.zone), n(d.band_lo), n(d.band_hi)))

	local c = d.components

	if c then
		out(string.format("pressure    : downs %s  custody %s  health %s  dominance %s  -> %s",
			n(c.downs), n(c.custody), n(c.health), n(c.dominance), n(c.pressure)))
	else
		out("pressure    : no tick has completed yet")
	end

	local m = d.multipliers

	out(string.format("multipliers : force x%s   pool x%s   sustain x%s   break x%s",
		n(m.force), n(m.force_pool), n(m.sustain), n(m.break_len)))
	out(string.format("strength    : %s", n(d.strength)))
	out(string.format("last tick   : %s   budget overruns: %s",
		d.last_tick_t and n(d.last_tick_t, 1) or "never", tostring(d.budget_overruns or 0)))
	out("-------------------------------------------------")

	return d
end
