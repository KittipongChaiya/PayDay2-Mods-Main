-- Stacker And Collector :: leveled logger
--
-- Silent by default (log_level 0 = OFF): a mod this small has no business
-- writing to anyone's console unless they ask. Raise the level from the mod
-- options page when you want to see which items were patched and why one was
-- skipped.
--
-- Messages are format strings, formatted only AFTER the level gate passes, so a
-- disabled level costs one integer comparison and nothing else.

local SNC = _G.StackerAndCollector

SNC.log = SNC.log or {}
local Log = SNC.log

Log.OFF = 0
Log.ERROR = 1
Log.WARN = 2
Log.INFO = 3
Log.DEBUG = 4

Log.PREFIX = "[Stacker And Collector] "
Log._level = Log._level or Log.OFF
-- Captured by the test harness; nil in game, where output goes to the console.
Log.sink = Log.sink or nil

function Log:set_level(level)
	if type(level) ~= "number" then
		return
	end
	self._level = math.max(self.OFF, math.min(self.DEBUG, math.floor(level)))
end

function Log:level()
	return self._level
end

local function emit(line)
	if Log.sink then
		Log.sink(line)

		return
	end

	local blt_log = rawget(_G, "log")

	if type(blt_log) == "function" then
		blt_log(line)
	end
end

function Log:_write(level, tag, fmt, ...)
	if level > self._level then
		return
	end

	-- A bad format string in a log call must never take the game down with it.
	local ok, msg = pcall(string.format, tostring(fmt), ...)

	emit(self.PREFIX .. tag .. (ok and msg or tostring(fmt)))
end

function Log:error(fmt, ...)
	self:_write(self.ERROR, "ERROR: ", fmt, ...)
end

function Log:warn(fmt, ...)
	self:_write(self.WARN, "WARN: ", fmt, ...)
end

function Log:info(fmt, ...)
	self:_write(self.INFO, "", fmt, ...)
end

function Log:debug(fmt, ...)
	self:_write(self.DEBUG, "DEBUG: ", fmt, ...)
end
