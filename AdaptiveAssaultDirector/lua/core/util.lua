-- Adaptive Assault Director :: pure numeric helpers. No engine access.

local AAD = _G.AdaptiveAssaultDirector
local U = {}
AAD.util = U

function U.clamp(v, lo, hi)
	if v < lo then
		return lo
	elseif v > hi then
		return hi
	end

	return v
end

function U.lerp(a, b, k)
	return a + (b - a) * k
end

function U.num(v, default)
	return type(v) == "number" and v or default
end

function U.count(t)
	local n = 0

	for _ in pairs(t) do
		n = n + 1
	end

	return n
end
