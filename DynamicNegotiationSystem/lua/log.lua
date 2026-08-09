-- Dynamic Negotiation System :: leveled logger
--
-- Off by default. Every call site is a plain statement whose return value nobody
-- reads, so logging can never influence control flow -- and when the level gates a
-- message out, the call costs one integer comparison and returns before the
-- string.format. That matters because a couple of these sit on hook paths.
--
-- Writes through the engine's global log(); with no engine present (headless
-- tests) it captures nothing and stays silent.

local DNS = _G.DynamicNegotiation

local L = {}
DNS.log = L

L.LEVEL = {
	off = 0,
	error = 1,
	warn = 2,
	info = 3,
	debug = 4,
}

L.level = L.LEVEL.off

-- Set the verbosity. Accepts either a level name or its number; anything else
-- leaves the current level untouched (a bad settings file must not break logging).
function L:set_level(v)
	if type(v) == "string" then
		v = self.LEVEL[v]
	end
	if type(v) == "number" and v >= self.LEVEL.off and v <= self.LEVEL.debug then
		self.level = v
	end
	return self.level
end

local function emit(level, prefix, fmt, ...)
	if level > L.level then return end
	local sink = rawget(_G, "log")
	if type(sink) ~= "function" then return end
	local ok, line = pcall(string.format, tostring(fmt), ...)
	if not ok then line = tostring(fmt) end
	sink("[DNS] " .. prefix .. line)
end

function L:err(fmt, ...) emit(self.LEVEL.error, "ERROR: ", fmt, ...) end
function L:warn(fmt, ...) emit(self.LEVEL.warn, "WARN: ", fmt, ...) end
function L:info(fmt, ...) emit(self.LEVEL.info, "", fmt, ...) end
function L:debug(fmt, ...) emit(self.LEVEL.debug, "debug: ", fmt, ...) end
