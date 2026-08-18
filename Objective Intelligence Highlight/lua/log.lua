-- Objective Intelligence Highlight :: levelled logger
--
-- A deliberately small logger: the mod has one job and a handful of subsystems,
-- so a structured logging pipeline would be more machinery than the problem
-- deserves. What it does guarantee:
--
--   * the level gate is checked BEFORE the message is formatted, so a disabled
--     debug line costs one integer comparison and nothing else;
--   * output goes through the global `log()` when the game provides it and
--     falls back to print() headlessly, so the same calls work in the suite;
--   * a logging failure can never propagate into the caller.
--
-- Level constants are frozen: users have `log_level = N` persisted in their
-- settings file, so renumbering would silently change their configuration.

local OIH = _G.ObjectiveIntel

OIH.log = OIH.log or {}
local Log = OIH.log

Log.OFF = 0
Log.ERROR = 1
Log.WARN = 2
Log.INFO = 3
Log.DEBUG = 4
Log.TRACE = 5

Log.PREFIX = "[Objective Intelligence Highlight] "

-- Default until config.lua loads and takes over. WARN keeps a stock install
-- quiet while still surfacing anything that actually went wrong.
Log._level = Log.WARN

local LEVEL_TAG = {
	[Log.ERROR] = "ERROR: ",
	[Log.WARN] = "WARN: ",
	[Log.INFO] = "",
	[Log.DEBUG] = "DEBUG: ",
	[Log.TRACE] = "TRACE: ",
}

function Log:level()
	return self._level
end

function Log:set_level(level)
	level = tonumber(level)
	if not level then return end
	if level < Log.OFF then level = Log.OFF end
	if level > Log.TRACE then level = Log.TRACE end
	self._level = level
end

-- True when a message at `level` would be emitted. Call sites that would have to
-- build an expensive argument (a table dump, a joined list) should ask first.
function Log:enabled(level)
	return level <= self._level
end

local function emit(text)
	local sink = rawget(_G, "log")
	if type(sink) == "function" then
		sink(text)
	else
		print(text)
	end
end

-- The single write path. `fmt` may contain string.format directives; formatting
-- happens only after the gate passes, and a malformed format string degrades to
-- the raw text instead of raising inside a game callback.
function Log:_write(level, fmt, ...)
	if level > self._level then return end
	local text = tostring(fmt)
	if select("#", ...) > 0 then
		local ok, formatted = pcall(string.format, text, ...)
		if ok then text = formatted end
	end
	pcall(emit, Log.PREFIX .. (LEVEL_TAG[level] or "") .. text)
end

function Log:error(fmt, ...) self:_write(Log.ERROR, fmt, ...) end
function Log:warn(fmt, ...) self:_write(Log.WARN, fmt, ...) end
function Log:info(fmt, ...) self:_write(Log.INFO, fmt, ...) end
function Log:debug(fmt, ...) self:_write(Log.DEBUG, fmt, ...) end
function Log:trace(fmt, ...) self:_write(Log.TRACE, fmt, ...) end

return Log
