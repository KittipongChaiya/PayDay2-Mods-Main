-- Enhanced Team AI (loud) :: leveled logging
--
-- Quiet by default: only errors reach the console until a player raises the
-- level from the options page. Two properties matter more than features here:
--
--   * The level gate is checked BEFORE string.format runs. A trace call on the
--     hot path must cost one integer comparison, not a formatted string that is
--     then thrown away.
--   * A bounded ring of recent records is kept regardless of console output, so
--     report() can show what happened without the player having had the
--     foresight to turn logging up first.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL and ETAL.util

local L = {}

L.LEVEL = { OFF = 0, ERROR = 1, WARN = 2, INFO = 3, DEBUG = 4, TRACE = 5 }
L.LEVEL_NAME = { [1] = "ERROR", [2] = "WARN", [3] = "INFO", [4] = "DEBUG", [5] = "TRACE" }

L.SUB = {
	boot = "boot",
	gate = "gate",
	patch = "patch",
	world = "world",
	analysis = "analysis",
	command = "command",
	tactics = "tactics",
	budget = "budget",
	interop = "interop",
	config = "config",
}

L.RECENT_CAPACITY = 200
L.PREFIX = "[Enhanced Team AI (loud)]"

L._level = L.LEVEL.ERROR
L._muted = {}
L._recent = {}
L._recent_head = 0
L._recent_n = 0

function L:level() return self._level end

function L:set_level(v)
	if type(v) ~= "number" then
		self._level = self.LEVEL.OFF
		return
	end
	local lo, hi = self.LEVEL.OFF, self.LEVEL.TRACE
	self._level = v < lo and lo or (v > hi and hi or math.floor(v))
end

function L:set_subsystem(sub, enabled)
	self._muted[sub] = (not enabled) or nil
end

function L:subsystem_enabled(sub)
	return not self._muted[sub]
end

function L:enabled(level, sub)
	return level <= self._level and not self._muted[sub]
end

function L:_record(level, sub, message)
	local cap = self.RECENT_CAPACITY
	self._recent_head = self._recent_head % cap + 1
	self._recent[self._recent_head] = {
		t = (_G.TimerManager and TimerManager:game():time()) or 0,
		level = level,
		sub = sub,
		message = message,
	}
	if self._recent_n < cap then self._recent_n = self._recent_n + 1 end
end

-- Oldest-first list of the retained records.
function L:recent()
	local out, n, cap = {}, self._recent_n, self.RECENT_CAPACITY
	for i = 1, n do
		out[i] = self._recent[(self._recent_head - n + i - 1) % cap + 1]
	end
	return out
end


function L:_emit(level, sub, fmt, ...)
	if not self:enabled(level, sub) then return end

	local message
	if select("#", ...) > 0 then
		local ok, formatted = pcall(string.format, fmt, ...)
		message = ok and formatted or (tostring(fmt) .. " <malformed log arguments>")
	else
		message = tostring(fmt)
	end

	self:_record(level, sub, message)

	if _G.log then
		_G.log(string.format("%s[%s][%s] %s", self.PREFIX, self.LEVEL_NAME[level] or "?", tostring(sub), message))
	end
end

function L:error(sub, fmt, ...) self:_emit(self.LEVEL.ERROR, sub, fmt, ...) end
function L:warn(sub, fmt, ...) self:_emit(self.LEVEL.WARN, sub, fmt, ...) end
function L:info(sub, fmt, ...) self:_emit(self.LEVEL.INFO, sub, fmt, ...) end
function L:debug(sub, fmt, ...) self:_emit(self.LEVEL.DEBUG, sub, fmt, ...) end
function L:trace(sub, fmt, ...) self:_emit(self.LEVEL.TRACE, sub, fmt, ...) end

if ETAL then ETAL.log = L end
if U then U.reset_errors() end

return L
