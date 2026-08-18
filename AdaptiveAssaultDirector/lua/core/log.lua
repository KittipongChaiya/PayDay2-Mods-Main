-- Adaptive Assault Director :: leveled logging. In game the sink is the BLT
-- console (`log`); tests inject their own sink.

local AAD = _G.AdaptiveAssaultDirector
local L = { _level = 2, _sink = nil }
AAD.log = L

local LEVELS = { debug = 1, info = 2, warn = 3, off = 4 }

function L.set_level(name)
	L._level = LEVELS[name] or 2
end

function L.set_sink(fn)
	L._sink = fn
end

local function emit(lvl, msg)
	if LEVELS[lvl] < L._level then
		return
	end

	local line = "[AAD:" .. lvl .. "] " .. tostring(msg)

	if L._sink then
		L._sink(line)
	elseif _G.log then
		_G.log(line)
	else
		io.write(line .. "\n")
	end
end

function L.debug(msg) emit("debug", msg) end
function L.info(msg) emit("info", msg) end
function L.warn(msg) emit("warn", msg) end
