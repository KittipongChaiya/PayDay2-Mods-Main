-- Civilian Intelligence :: leveled logger
--
-- Off by default. A shipped mod that writes to the BLT log on every civilian alert
-- would drown every other mod's diagnostics in a busy heist, so nothing is emitted
-- until the player raises the level in the options menu.
--
-- Two properties matter more than anything the logger prints:
--
--   * IT CANNOT THROW. These calls happen inside hook bodies that the engine
--     invokes in the middle of a civilian's detection pass. A format string that
--     does not match its arguments is an ordinary mistake, and here it would be a
--     crash -- so formatting is guarded and degrades to the raw message.
--   * IT COSTS NOTHING WHEN OFF. The level check happens before the arguments are
--     formatted, so a disabled debug line is one integer comparison.
--
-- No engine dependency beyond the global log() sink, whose absence is tolerated.

local CI = _G.CivilianIntelligence

local L = {}
CI.log = L

-- 0 off, 1 error, 2 warn, 3 info, 4 debug. Each level admits itself and everything
-- more severe, so raising the level only ever adds lines.
L.OFF, L.ERROR, L.WARN, L.INFO, L.DEBUG = 0, 1, 2, 3, 4
L.MAX_LEVEL = 4

local level = L.OFF

function L:level() return level end

-- Clamped rather than trusted: the level arrives from a settings file the player can
-- edit by hand, and an out-of-range value must not silently disable the logger or
-- index past the prefix table.
function L:set_level(v)
	if type(v) == "string" then v = tonumber(v) end
	if type(v) ~= "number" or v ~= v then v = L.OFF end
	if v < L.OFF then v = L.OFF end
	if v > L.MAX_LEVEL then v = L.MAX_LEVEL end
	level = math.floor(v)
	return level
end

local PREFIX = { "ERROR", "WARN", "INFO", "DEBUG" }

-- Format guarded end to end. string.format raises on a mismatched argument list, and
-- the caller is a hook body inside engine code -- so a bad line degrades to the raw
-- format string rather than propagating.
local function render(severity, fmt, ...)
	local body
	if select("#", ...) > 0 then
		local ok, formatted = pcall(string.format, fmt, ...)
		body = ok and formatted or tostring(fmt)
	else
		body = tostring(fmt)
	end
	return "[CI][" .. (PREFIX[severity] or "?") .. "] " .. body
end

-- The engine's global log() is the sink. It is absent during early load and under a
-- bare test harness, which is not an error -- there is simply nowhere to write.
local function emit(line)
	local sink = rawget(_G, "log")
	if type(sink) == "function" then pcall(sink, line) end
end

local function make(severity)
	return function(_self, fmt, ...)
		if level < severity then return end
		emit(render(severity, fmt, ...))
	end
end

L.error = make(L.ERROR)
L.warn  = make(L.WARN)
L.info  = make(L.INFO)
L.debug = make(L.DEBUG)

return L
