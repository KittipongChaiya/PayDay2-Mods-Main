-- Objective Intelligence Highlight :: visibility policy
--
-- The last gate before anything is drawn. Category resolution decides what a
-- target *is*; this decides whether the player is allowed to see it.
--
-- The rule that matters most is exposure. A target is exposed when the mission
-- script has actually made it live -- its interaction is active and not disabled,
-- and the chain that makes it significant runs through enabled elements only.
-- Anything else is a future objective, and revealing one is a spoiler, so it
-- takes an explicit opt-in.
--
-- This module is the single place that opt-in is honoured. Adapters run BEFORE
-- it, precisely so an adapter cannot widen what is visible.
--
-- Pure: it is handed a candidate and a settings reader.

local OIH = _G.ObjectiveIntel
local C = OIH.const
local Config = OIH.config

OIH.visibility = OIH.visibility or {}
local Visibility = OIH.visibility

local REJECT = C.REJECT

-- candidate fields:
--   category  -- from classify_category (nil means unclassified)
--   exposed   -- the mission has legitimately made this live
--   completed -- already used
--
-- `cfg` defaults to the live config; tests pass a stub. Returns visible, reason.
function Visibility.evaluate(candidate, cfg)
	cfg = cfg or Config
	candidate = type(candidate) == "table" and candidate or {}

	if not cfg:get("enabled") then
		return false, REJECT.DISABLED
	end

	local category = candidate.category
	if not category then
		return false, REJECT.NO_CATEGORY
	end

	local toggle = Config.CATEGORY_TOGGLE_KEY[category]
	if toggle and not cfg:get(toggle) then
		return false, REJECT.CATEGORY_OFF
	end

	-- Two kinds of carryable the player already knows about. They classify as
	-- collectibles like any other bag -- the engine draws no distinction -- so the
	-- filter belongs here, where "may the player see it" is decided, rather than in
	-- classification, where "what is it" is.
	if candidate.is_body_bag and not cfg:get("highlight_body_bags") then
		return false, REJECT.BODY_BAG
	end

	if candidate.is_dropped_bag and not cfg:get("highlight_dropped_bags") then
		return false, REJECT.DROPPED_BAG
	end

	if not candidate.exposed and not cfg:get("reveal_unexposed") then
		return false, REJECT.NOT_EXPOSED
	end

	return true, nil
end

-- Whether the mod should analyse gated chains at all. When the spoiler switch is
-- off the reachability walk is run in enabled-only mode, which is both cheaper
-- and the reason unexposed targets never even become candidates.
function Visibility.require_enabled_chain(cfg)
	cfg = cfg or Config
	return not cfg:get("reveal_unexposed")
end

return Visibility
