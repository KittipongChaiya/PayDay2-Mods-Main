-- Auto Loot Bots :: log record formatters
--
-- Turns a structured record (see logging/core.lua) into a line of text. Two
-- renderings, for two different readers:
--
--   text(rec)  for a human scanning the SuperBLT log. Fixed column order and
--              padding so consecutive lines align and the eye can follow one
--              column (a bot, a subsystem) down the page.
--   json(rec)  for a machine. JSON Lines -- one self-contained object per line,
--              so a log can be filtered with any JSON tool without needing the
--              whole file to parse as a single document.
--
-- A record carrying `legacy` (produced by the lua/log.lua compatibility facade)
-- is emitted verbatim by the text formatter, which is what keeps the mod's
-- historical console output byte-identical.
--
-- Pure string manipulation, no engine dependency.

local ALB = _G.AutoLootBots
local L = ALB.logger

ALB.log_format = ALB.log_format or {}
local F = ALB.log_format

--============================================================================
-- colour
--============================================================================
-- ANSI SGR codes. These are only meaningful on a terminal that interprets them;
-- the SuperBLT log is an ordinary file, where the escapes would be noise. That is
-- why colour is opt-in (`log_color`) rather than auto-detected -- there is no TTY
-- to probe from inside the game.
F.RESET = "\27[0m"
F.COLOR = {
	[L.ERROR] = "\27[1;31m", -- bright red
	[L.WARN] = "\27[1;33m",  -- bright yellow
	[L.INFO] = "\27[0;37m",  -- light grey
	[L.DEBUG] = "\27[0;36m", -- cyan
	[L.TRACE] = "\27[0;90m", -- dark grey
}

function F.colorize(lvl, text)
	local c = F.COLOR[lvl]
	if not c then return text end
	return c .. text .. F.RESET
end

--============================================================================
-- text
--============================================================================
-- Column order is chosen so the most-filtered fields come first: you usually
-- scan for a level or a subsystem, then narrow to a bot, then read the message.
--
--   [ALB] hh:mm:ss.mmm f<frame> t<tick> LEVEL subsystem  bot/state task/bag  message
--
-- Entity fields collapse to a compact group and are skipped entirely when the
-- record carries none of them, so subsystem-level lines stay short.
-- Note the tostring() on rec.bot. `log.lua`'s documented context API accepts a
-- bare key -- `{ bot = key }` -- and five call sites (navigation, priorities and
-- three in relay) pass `job.bot_key`, which is USERDATA in-engine. This was the
-- one entity field that went into table.concat uncoerced, and it raised
-- "invalid value (userdata) at index 1 in table for 'concat'" in a live heist.
--
-- The formatter has to be TOTAL. It is the layer that explains other failures and
-- is documented as unable to influence anything, so it must render whatever a
-- call site can legally hand it rather than trusting callers to pre-coerce.
local function entity_part(rec)
	local none = L.NONE
	local parts
	if rec.bot ~= none then
		parts = { tostring(rec.bot) }
		if rec.ai_state ~= none then parts[#parts + 1] = "/" .. tostring(rec.ai_state) end
	end
	local ids
	if rec.task ~= none then ids = "task=" .. tostring(rec.task) end
	if rec.bag ~= none then
		ids = (ids and (ids .. " ") or "") .. "bag=" .. tostring(rec.bag)
	end
	if not parts and not ids then return "" end
	return (parts and table.concat(parts) or "") .. (ids and ((parts and " " or "") .. ids) or "") .. " "
end

-- Render `rec`. `color` forces ANSI on/off; when nil it follows the live setting.
function F.text(rec, color)
	if rec.legacy then return rec.legacy end
	if color == nil then
		color = (ALB.settings and ALB.settings.log_color) and true or false
	end
	local line = string.format("[ALB] %s f%d t%d %-5s %-11s %s%s",
		tostring(rec.ts), rec.frame or 0, rec.tick or 0,
		tostring(rec.lvl_name), tostring(rec.sub),
		entity_part(rec), tostring(rec.msg))
	if rec.mission and rec.mission ~= L.NONE then
		line = line .. "  <" .. tostring(rec.mission) .. ">"
	end
	if color then return F.colorize(rec.lvl, line) end
	return line
end

--============================================================================
-- json
--============================================================================
-- Escape per RFC 8259: the two mandatory escapes, the short forms for the common
-- control characters, and \u00XX for everything else below 0x20. Without this a
-- message containing a quote or a newline would corrupt the whole log file.
local JSON_ESCAPE = {
	['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
	["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escape(s)
	return (tostring(s):gsub('[%c"\\]', function(c)
		return JSON_ESCAPE[c] or string.format("\\u%04x", c:byte())
	end))
end

-- Numbers go in bare, everything else is quoted. The placeholder "-" is a string,
-- so a consumer can tell "no bot involved" from a bot literally named 0.
local function value(v)
	if type(v) == "number" then
		-- %.14g keeps integers integral and avoids scientific notation for game times.
		return string.format("%.14g", v)
	end
	if type(v) == "boolean" then return tostring(v) end
	return '"' .. escape(v) .. '"'
end

-- Field order is fixed so records diff cleanly and a human can read raw JSON.
local JSON_FIELDS = {
	"ts", "game_t", "frame", "tick", "lvl", "sub",
	"bot", "ai_state", "task", "bag", "mission", "msg",
}

function F.json(rec)
	local parts = {}
	for _, key in ipairs(JSON_FIELDS) do
		-- `lvl` is exported by name: "INFO" is far more useful to a log consumer
		-- than the internal integer, which is an implementation detail.
		local v = (key == "lvl") and (rec.lvl_name or rec.lvl) or rec[key]
		if v ~= nil then
			parts[#parts + 1] = '"' .. key .. '":' .. value(v)
		end
	end
	if type(rec.extra) == "table" then
		for k, v in pairs(rec.extra) do
			if type(v) == "number" or type(v) == "string" or type(v) == "boolean" then
				parts[#parts + 1] = '"' .. escape(k) .. '":' .. value(v)
			end
		end
	end
	return "{" .. table.concat(parts, ",") .. "}"
end
