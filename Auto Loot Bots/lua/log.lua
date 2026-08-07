-- Auto Loot Bots :: leveled logger (compatibility facade)
--
-- This was the mod's whole logger through v4.0. It is now a thin facade over the
-- structured core in logging/core.lua, kept because the API is used at ~47 call
-- sites across the mod and, being on the global ALB table, is part of the surface
-- other mods can drive.
--
-- The contract this facade preserves exactly:
--   * the same five methods, taking a single already-built message string;
--   * the same numeric level constants (see logging/core.lua -- they are frozen
--     because users have log_level=N persisted in their settings file);
--   * byte-identical console output, via the record's `legacy` field, which the
--     console sink writes verbatim.
--
-- New code should prefer the structured API, which is cheaper and carries far
-- more context:
--     ALB.logger:debug(ALB.logger.SUB.nav, { bot = key }, "recovered after %ds", n)
-- The difference that matters: the structured call formats its message only after
-- the level gate passes, whereas a facade call has already built its string by
-- the time it gets here.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.log = ALB.log or {}
local Log = ALB.log

-- Mirrored from the core so third-party callers reading ALB.log.DEBUG keep working.
Log.OFF = L.OFF
Log.ERROR = L.ERROR
Log.WARN = L.WARN
Log.INFO = L.INFO
Log.DEBUG = L.DEBUG
Log.TRACE = L.TRACE

Log.PREFIX = "[Auto Loot Bots] "

function Log:level()
	return L:level()
end

-- Route a legacy call into the structured pipeline. `tag` reproduces the historical
-- prefix, which travels on the record as `legacy` for the console sink to write
-- verbatim; the record still carries the full set of structured fields, so legacy
-- calls show up in the ring buffer and the JSON log like any other.
local function legacy(lvl, sub, tag, msg)
	if not L.enabled then return end
	if not L._gate[sub][lvl] then return end
	local text = tostring(msg)
	L:_dispatch(lvl, sub, { legacy = Log.PREFIX .. tag .. text }, "%s", text)
end

function Log:error(msg) legacy(L.ERROR, L.SUB.misc, "ERROR: ", msg) end
function Log:warn(msg) legacy(L.WARN, L.SUB.misc, "WARN: ", msg) end
function Log:info(msg) legacy(L.INFO, L.SUB.misc, "", msg) end
function Log:debug(msg) legacy(L.DEBUG, L.SUB.misc, "DEBUG: ", msg) end

-- Category-tagged debug line, e.g. log:c("nav", "recovered"). Where the category
-- names a registered subsystem it becomes the record's subsystem, so these lines
-- respond to the subsystem filter like any structured call; otherwise it falls
-- back to `misc` and the category survives only in the printed text.
function Log:c(category, msg)
	local cat = tostring(category)
	local sub = L.SUB[cat] or L.SUB.misc
	legacy(L.DEBUG, sub, "[" .. cat .. "] ", msg)
end
