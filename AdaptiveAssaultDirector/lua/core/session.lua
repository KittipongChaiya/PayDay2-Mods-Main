-- Adaptive Assault Director :: per-heist lifecycle flags. Plain state holder.

local AAD = _G.AdaptiveAssaultDirector
local SS = {}
AAD.session = SS

function SS.new()
	return { started = false, is_host = false, dormant = false }
end

function SS.start(s, is_host)
	s.started = true
	s.is_host = is_host and true or false
	s.dormant = false
end

function SS.stop(s)
	s.started = false
	s.dormant = false
end
