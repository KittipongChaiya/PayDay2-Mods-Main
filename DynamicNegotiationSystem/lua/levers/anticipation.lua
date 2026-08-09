-- Dynamic Negotiation System :: L1 -- a longer stand-off before the assault
--
-- Vanilla already models police hesitation: GroupAIStateBesiege:_begin_assault_task
-- adds `assault.hostage_hesitation_delay` to the anticipation phase when hostages
-- are held. This lever does not reimplement that -- it briefly makes that number
-- bigger, and lets vanilla do the rest.
--
-- Why a bracket rather than adjusting the result afterwards:
-- _begin_assault_task derives four things from one local -- phase_end_t, the
-- hesitation flag, the VO delay, and the HUD anticipation bar. The HUD call in
-- particular cannot be redone: HUDManager:setup_anticipation clears its dialog
-- schedule and re-inserts nothing on a second call, so a post-hoc fix would leave
-- the assault countdown silent. Adjusting the input instead keeps all four
-- consistent, exactly as vanilla computes them.
--
-- Why ADD to every entry rather than scale them: vanilla reads the leaf through
-- _get_difficulty_dependent_value, which lerps between two adjacent entries. The
-- lerp of shifted endpoints is the shifted lerp, so adding the bonus to each entry
-- adds exactly that many seconds whatever the difficulty ramp is -- no rounding,
-- no difficulty-dependent surprise.
--
-- Crash safety: the pristine table is never mutated. A NEW table is installed and
-- the original object is parked in the session, so restore() only has to put a
-- reference back. restore() is idempotent and callable from any boundary, and
-- apply() recovers a leaked override first -- so even if the engine throws between
-- the pre- and post-hook, the next assault starts from vanilla values.

local DNS = _G.DynamicNegotiation
local U = DNS.util
local S = DNS.session

local A = {}
DNS.lever_anticipation = A

A.OVERRIDE = "hesitation"
A.KEY = "hostage_hesitation_delay"

-- The container holding the hesitation leaf, or nil if this state does not have
-- one (a GroupAI state the mod does not understand, or a game build that moved it).
local function container_of(state)
	if type(state) ~= "table" then return nil end
	local assault = U.get(state, "_tweak_data", "assault")
	if type(assault) ~= "table" then return nil end
	return assault
end

-- A leaf is usable only if it is a non-empty array of finite numbers -- anything
-- else means another mod has replaced it with something we must not touch.
local function usable_leaf(leaf)
	if type(leaf) ~= "table" then return false end
	local n = #leaf
	if n < 1 then return false end
	for i = 1, n do
		if not U.is_finite(leaf[i]) then return false end
	end
	return true
end

-- Put the pristine table back. Idempotent: returns false when nothing is owned,
-- which is what lets every boundary call it unconditionally. The payload carries
-- its own container, so the caller does not have to supply the right state object.
function A.restore()
	local payload = S.release(A.OVERRIDE)
	if type(payload) ~= "table" then return false end

	local ok = U.try(function()
		payload.container[A.KEY] = payload.original
	end)
	if not ok then
		DNS.log:warn("could not restore the hesitation delay")
		return false
	end
	DNS.log:debug("hesitation delay restored")
	return true
end

-- Install a hesitation leaf that is `bonus_s` seconds longer. Returns true only if
-- the swap actually happened.
function A.apply(state, bonus_s)
	-- Recover a leak from a previous bracket before reading anything, so the bonus
	-- is always measured against vanilla values rather than compounding.
	A.restore()

	local bonus = U.num(bonus_s, 0)
	if bonus <= 0 then return false end

	local container = container_of(state)
	if not container then return false end

	local original = container[A.KEY]
	if not usable_leaf(original) then return false end

	local extended = U.copy_array(original)
	for i = 1, #extended do extended[i] = extended[i] + bonus end

	if not S.own(A.OVERRIDE, { container = container, original = original }) then
		return false
	end

	container[A.KEY] = extended
	DNS.log:debug("hesitation delay +%.1fs", bonus)
	return true
end
