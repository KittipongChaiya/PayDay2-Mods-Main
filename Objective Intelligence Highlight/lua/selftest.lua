-- Objective Intelligence Highlight :: diagnostics
--
-- One report, written to the log, answering the questions that actually come up
-- when the mod appears to be doing nothing: did the mission graph build, how many
-- interactables are being watched, how many became targets, and -- the useful one
-- -- which mission interactions the generic analysis could not place.
--
-- That last list is the input to writing an adapter, which is why it exists at
-- all. It is only gathered when asked for; nothing here runs on a normal frame.

local OIH = _G.ObjectiveIntel
local Log = OIH.log
local Config = OIH.config
local Events = OIH.events
local State = OIH.mission_state
local Visibility = OIH.visibility
local Registry = OIH.registry
local Controller = OIH.controller

OIH.selftest = OIH.selftest or {}
local Selftest = OIH.selftest

-- Mission interactions that are live but that the generic rules left alone.
--
-- This runs THE pipeline, not a copy of it: `Controller:build_candidate` returns
-- a diagnosis alongside its nil, so the report cannot drift from what is actually
-- on screen. The previous version duplicated candidate assembly and had already
-- diverged on the tweak-data fallback, on whether the spoiler setting was
-- honoured, and on whether used targets counted as unresolved.
function Selftest.unresolved()
	local out = {}
	if not Controller:is_active() then return out end

	local require_enabled_chain = Visibility.require_enabled_chain()

	for _, entry in ipairs(Controller:world().units) do
		local candidate, diagnosis = Controller:build_candidate(entry, require_enabled_chain)
		if not candidate and diagnosis then
			out[#out + 1] = diagnosis
		end
	end

	table.sort(out, function(a, b) return tostring(a.tweak) < tostring(b.tweak) end)
	return out
end

-- Write the full report. Emitted at INFO so it appears without the player having
-- to raise the log level first -- they asked for it by pressing the button.
function Selftest.report()
	local stats = Controller:stats()

	Log:info("---- diagnostic report ----")
	Log:info("version %s, active: %s, adapters: %d",
		tostring(OIH.VERSION), tostring(stats.active), stats.adapters)
	Log:info("mission graph: built=%s elements=%d interactions=%d generation=%d",
		tostring(stats.graph.built), stats.graph.elements, stats.graph.interactions, stats.graph.generation)
	Log:info("reachability: %d walk(s), %d cached result(s)",
		stats.reachability.walks, stats.reachability.cached)
	Log:info("watching %d interactable(s), %d tracked target(s) after %d evaluation(s)",
		stats.units, stats.targets, stats.evaluations)
	Log:info("presenting %d outline(s) and %d marker(s)",
		stats.presentation.outlines, stats.presentation.markers)

	local active = State:active_ids()
	Log:info("active objective(s): %s", #active > 0 and table.concat(active, ", ") or "none")

	local dropped = Events:dropped()
	if dropped > 0 then
		Log:info("event queue overflowed %d time(s); highlights may be stale", dropped)
	end

	local by_category = {}
	for _, key in ipairs(Registry:keys()) do
		local target = Registry:get(key)
		if target then
			by_category[target.category] = (by_category[target.category] or 0) + 1
		end
	end
	for _, category in ipairs(OIH.const.CATEGORY_ORDER) do
		if by_category[category] then
			Log:info("  %s: %d", category, by_category[category])
		end
	end

	local unresolved = Selftest.unresolved()
	if #unresolved == 0 then
		Log:info("no unresolved live interactions")
	else
		Log:info("%d unresolved live interaction(s):", #unresolved)
		for _, item in ipairs(unresolved) do
			Log:info("  tweak=%s element=%s (%d linked) -- %s",
				tostring(item.tweak), tostring(item.element_id), item.element_count, item.reason)
		end
	end

	Log:info("---- end of report ----")
	return stats
end

-- Called from the controller when `debug_report` is on, so the unresolved list is
-- recorded as it happens rather than only on request.
function Selftest.maybe_log_unresolved()
	if not Config:get("debug_report") then return end
	for _, item in ipairs(Selftest.unresolved()) do
		Log:info("unresolved: tweak=%s element=%s -- %s",
			tostring(item.tweak), tostring(item.element_id), item.reason)
	end
end

return Selftest
