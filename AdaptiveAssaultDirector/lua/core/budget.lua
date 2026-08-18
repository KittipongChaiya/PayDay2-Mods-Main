-- Adaptive Assault Director :: per-tick CPU guard. An overrun costs the next
-- tick (stale multipliers are harmless -- they only matter at phase moments).

local AAD = _G.AdaptiveAssaultDirector
local B = {}
AAD.budget = B

function B.new(cap_seconds, clock)
	local b = { cap = cap_seconds, skip_next = false, overruns = 0 }

	function b.run(fn)
		if b.skip_next then
			b.skip_next = false

			return false
		end

		local t0 = clock()

		fn()

		if clock() - t0 > b.cap then
			b.skip_next = true
			b.overruns = b.overruns + 1
		end

		return true
	end

	return b
end
