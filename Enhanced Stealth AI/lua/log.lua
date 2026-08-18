-- Enhanced Stealth AI -- level-gated logging.
--
-- Engine-free: falls back to print() when the BLT `log` global is absent, so
-- the test harness can load this module unchanged.

local ESAI = _G.EnhancedStealthAI

local Log = {}

ESAI.Log = Log

Log.LEVELS = {
	off = 0,
	warn = 1,
	info = 2,
	debug = 3
}

Log.LEVEL_NAMES = {
	[0] = "off",
	[1] = "warn",
	[2] = "info",
	[3] = "debug"
}

Log._level = Log.LEVELS.warn

function Log:set_level(name)
	local lvl = Log.LEVELS[name]

	if lvl == nil then
		return false
	end

	self._level = lvl

	return true
end

function Log:level_name()
	return Log.LEVEL_NAMES[self._level] or "warn"
end

function Log:is_debug()
	return self._level >= Log.LEVELS.debug
end

local function emit(msg)
	if _G.log then
		_G.log(msg)
	else
		print(msg)
	end
end

local function build(tag, fmt, ...)
	local body

	if select("#", ...) > 0 then
		local ok, formatted = pcall(string.format, fmt, ...)

		body = ok and formatted or tostring(fmt)
	else
		body = tostring(fmt)
	end

	return string.format("%s[%s] %s", ESAI.LOG_PREFIX, tag, body)
end

function Log:warn(fmt, ...)
	if self._level >= Log.LEVELS.warn then
		emit(build("warn", fmt, ...))
	end
end

function Log:info(fmt, ...)
	if self._level >= Log.LEVELS.info then
		emit(build("info", fmt, ...))
	end
end

function Log:debug(fmt, ...)
	if self._level >= Log.LEVELS.debug then
		emit(build("debug", fmt, ...))
	end
end
