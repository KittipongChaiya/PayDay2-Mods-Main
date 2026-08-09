-- Enhanced Police AI :: suppression
--
-- Vanilla spends smoke and flashbangs whenever a push happens to coincide with an
-- expired cooldown, and re-arms that cooldown at a random point inside
-- tweak_data.group_ai.smoke_and_flash_grenade_timeout (groupaistatebesiege.lua
-- :3550). The result is grenades that land after an entry as often as before it.
--
-- This module opens the window deliberately: when a squad is committing to an
-- entry this cycle and somebody in the manoeuvre carries grenades. It uses the low
-- end of vanilla's own range as the re-arm interval rather than a random point in
-- it -- and never anything shorter. That floor is read from the game's tweak data
-- via the snapshot, so a modded or updated cooldown is respected automatically.
--
-- Pure: decides, records nothing. The writer applies the result and stores the
-- window on the session.

local EPA = _G.EnhancedPoliceAI
local U = EPA.util

local SP = {}
EPA.suppression = SP

-- movers: the manoeuvres planned this cycle, each { can_suppress = bool,
-- committing = bool }. Returns { open, earliest_next }.
function SP.decide(snap, movers, session, config)
	if config.get("suppression") == false then return { open = false } end
	if type(snap) ~= "table" or type(movers) ~= "table" then return { open = false } end

	local grenades = snap.grenades
	if type(grenades) ~= "table" then return { open = false } end

	local t = U.num(snap.t, 0)
	local min_interval = U.num(grenades.min_interval, 25)
	local earliest_next = t + min_interval

	-- Vanilla's own availability flag has the last word: if the director says
	-- there is nothing to spend, there is nothing to spend.
	if not grenades.available then
		return { open = false, earliest_next = earliest_next }
	end

	-- The floor. The window may not re-open until vanilla's own minimum cooldown
	-- has elapsed since the last one the mod opened.
	local last = U.num(session and session.grenade_window_t, nil)
	if last and t - last < min_interval then
		return { open = false, earliest_next = last + min_interval }
	end

	-- Grenades support an entry. With nobody entering there is nothing to support,
	-- and spending them would waste the cooldown that the next entry needs.
	local supported = false
	for i = 1, #movers do
		local m = movers[i]
		if m and m.committing and m.can_suppress then
			supported = true
			break
		end
	end
	if not supported then
		return { open = false, earliest_next = earliest_next }
	end

	return { open = true, earliest_next = earliest_next }
end

return SP
