-- Dynamic Negotiation System :: unit tests for the three assault levers
--
--   levers/anticipation.lua   longer stand-off before the assault starts
--   levers/force.lua          fewer attackers committed to it
--   levers/control_window.lua longer negotiation window before the next one
--
-- The anticipation lever is the riskiest thing the mod does: it brackets a vanilla
-- call with a temporary tweak-data swap. Most of the tests below are about the
-- restore path, because a leaked override would corrupt a global table for the
-- rest of the session.

local T = _G.__DNS_T
local mock = _G.__DNS_mock

mock.fresh_dns()
mock.install_engine()
mock.load("log.lua")
mock.load("core/util.lua")
mock.load("config.lua")
mock.load("core/session.lua")
mock.load("levers/anticipation.lua")
mock.load("levers/force.lua")
mock.load("levers/control_window.lua")

local DNS = _G.DynamicNegotiation
local A = DNS.lever_anticipation
local F = DNS.lever_force
local CW = DNS.lever_control_window
local S = DNS.session

-- What vanilla computes from the hesitation leaf: lerp between two adjacent
-- entries by the difficulty ramp (GroupAIStateBase:_get_difficulty_dependent_value).
local function difficulty_dependent_value(leaf, index, ramp)
	return leaf[index] + (leaf[index + 1] - leaf[index]) * ramp
end

local function fresh_state()
	S.reset()
	return mock.group_ai_state { hostages = 4 }
end

--============================================================================
-- L1 anticipation
--============================================================================

T.test("a zero bonus leaves the tweak data untouched and claims nothing", function()
	local st = fresh_state()
	local before = st._tweak_data.assault.hostage_hesitation_delay
	T.falsy(A.apply(st, 0))
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, before, "the original table must still be in place")
	T.falsy(S.is_owned("hesitation"))
end)

T.test("a bonus adds exactly that many seconds to every entry", function()
	local st = fresh_state()
	T.truthy(A.apply(st, 20))
	local leaf = st._tweak_data.assault.hostage_hesitation_delay
	for i = 1, #leaf do
		T.eq(leaf[i], 50, "entry " .. i .. " should be the vanilla 30 plus the 20s bonus")
	end
end)

T.test("the value vanilla actually computes rises by exactly the bonus, at any difficulty", function()
	-- This is why the bonus is added to every entry rather than scaling them: the
	-- lerp of shifted endpoints is the shifted lerp, so the added time is the same
	-- whatever the difficulty ramp happens to be.
	local st = fresh_state()
	local pristine = DNS.util.copy_array(st._tweak_data.assault.hostage_hesitation_delay)
	A.apply(st, 17)
	local shifted = st._tweak_data.assault.hostage_hesitation_delay

	for _, ramp in ipairs({ 0, 0.25, 0.5, 1 }) do
		for index = 1, 2 do
			T.near(difficulty_dependent_value(shifted, index, ramp),
				difficulty_dependent_value(pristine, index, ramp) + 17, 1e-9,
				"ramp " .. ramp .. " index " .. index)
		end
	end
end)

T.test("apply never mutates the pristine table -- it swaps in a new one", function()
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	A.apply(st, 25)
	T.neq(st._tweak_data.assault.hostage_hesitation_delay, pristine, "a new table must be installed")
	T.eq(pristine[1], 30, "the original table's values must be untouched")
end)

T.test("restore puts the original table back, by identity", function()
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	A.apply(st, 25)
	T.truthy(A.restore(st))
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, pristine)
	T.falsy(S.is_owned("hesitation"))
end)

T.test("restore is idempotent -- calling it repeatedly is a safe no-op", function()
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	A.apply(st, 25)
	T.truthy(A.restore(st))
	T.falsy(A.restore(st))
	T.falsy(A.restore(st))
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, pristine)
end)

T.test("restore without a matching apply does nothing at all", function()
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	T.falsy(A.restore(st))
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, pristine)
end)

T.test("a leaked override is recovered by the next apply, not compounded", function()
	-- This is the crash case: vanilla throws between the pre-hook and the post-hook,
	-- so restore never runs. The next assault must start from pristine values, NOT
	-- from the already-inflated ones.
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	A.apply(st, 30)
	-- ... vanilla throws here; no restore happens ...
	T.truthy(A.apply(st, 10), "a second apply must succeed, having recovered the first")
	local leaf = st._tweak_data.assault.hostage_hesitation_delay
	T.eq(leaf[1], 40, "30 vanilla + 10 bonus -- not 30 + 30 + 10")
	A.restore(st)
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, pristine)
end)

T.test("restore from any boundary recovers a leak, even a different state object", function()
	local st = fresh_state()
	local pristine = st._tweak_data.assault.hostage_hesitation_delay
	A.apply(st, 30)
	-- The restore call arrives later from _end_regroup_task or simulation end; the
	-- payload carries its own container, so the argument does not have to match.
	T.truthy(A.restore(nil))
	T.eq(st._tweak_data.assault.hostage_hesitation_delay, pristine)
end)

T.test("a missing or malformed tweak table is skipped, never patched", function()
	for _, mangle in ipairs({
		function(st) st._tweak_data = nil end,
		function(st) st._tweak_data.assault = nil end,
		function(st) st._tweak_data.assault.hostage_hesitation_delay = nil end,
		function(st) st._tweak_data.assault.hostage_hesitation_delay = {} end,
		function(st) st._tweak_data.assault.hostage_hesitation_delay = { "thirty" } end,
	}) do
		local st = fresh_state()
		mangle(st)
		T.falsy(A.apply(st, 20))
		T.falsy(S.is_owned("hesitation"), "nothing may be claimed when nothing was patched")
	end
end)

T.test("apply on a nil state is refused without throwing", function()
	fresh_state()
	T.falsy(A.apply(nil, 20))
	T.falsy(A.apply("state", 20))
	T.falsy(S.is_owned("hesitation"))
end)

T.test("a junk bonus is treated as no bonus", function()
	local st = fresh_state()
	for _, bad in ipairs({ 0 / 0, math.huge, -20 }) do
		T.falsy(A.apply(st, bad))
	end
	T.falsy(A.apply(st, nil))
	T.falsy(S.is_owned("hesitation"))
end)

--============================================================================
-- L3 force
--============================================================================

T.test("a multiplier of one leaves the committed force untouched", function()
	local task = { force = 16 }
	T.falsy(F.apply(task, 1))
	T.eq(task.force, 16)
end)

T.test("a multiplier below one reduces the committed force", function()
	local task = { force = 16 }
	T.truthy(F.apply(task, 0.75))
	T.eq(task.force, 12)
end)

T.test("the reduced force stays a whole number of attackers", function()
	local task = { force = 17 }
	F.apply(task, 0.75)
	T.eq(task.force, math.floor(task.force), "a fractional enemy count is meaningless")
end)

T.test("force is never reduced below the absolute floor", function()
	local task = { force = 5 }
	F.apply(task, 0.1)
	T.lte(F.MIN_FORCE, task.force)
end)

T.test("a force already at or below the floor is left alone", function()
	local task = { force = 2 }
	F.apply(task, 0.5)
	T.eq(task.force, 2, "softening must never INCREASE the force to reach the floor")
end)

T.test("a junk multiplier or a junk force is refused without throwing", function()
	local task = { force = 16 }
	T.falsy(F.apply(task, 0 / 0))
	T.falsy(F.apply(task, nil))
	T.falsy(F.apply(task, 0))
	T.falsy(F.apply(task, -1))
	T.eq(task.force, 16)

	T.falsy(F.apply({ force = "lots" }, 0.5))
	T.falsy(F.apply({}, 0.5))
	T.falsy(F.apply(nil, 0.5))
end)

--============================================================================
-- L2 control window
--============================================================================

T.test("a zero bonus leaves the next assault time untouched", function()
	local td = { assault = { next_dispatch_t = 500 } }
	T.eq(CW.apply(td, 0), 0)
	T.eq(td.assault.next_dispatch_t, 500)
end)

T.test("a bonus pushes the next assault further out and reports what it added", function()
	local td = { assault = { next_dispatch_t = 500 } }
	T.eq(CW.apply(td, 25), 25)
	T.eq(td.assault.next_dispatch_t, 525)
end)

T.test("an assault with no scheduled time is left entirely alone", function()
	-- next_dispatch_t is nil while an assault is running or when a mission script
	-- has taken control of the schedule. Adding to nil would either crash or
	-- silently schedule an assault that vanilla did not want.
	local td = { assault = {} }
	T.eq(CW.apply(td, 25), 0)
	T.eq(td.assault.next_dispatch_t, nil)
end)

T.test("a mission-script-disabled assault is never rescheduled", function()
	local td = { assault = { next_dispatch_t = 500, disabled = true } }
	T.eq(CW.apply(td, 25), 0)
	T.eq(td.assault.next_dispatch_t, 500)
end)

T.test("a malformed task table is refused without throwing", function()
	T.eq(CW.apply(nil, 25), 0)
	T.eq(CW.apply({}, 25), 0)
	T.eq(CW.apply({ assault = "soon" }, 25), 0)
	T.eq(CW.apply({ assault = { next_dispatch_t = "soon" } }, 25), 0)
end)

T.test("a junk bonus adds nothing", function()
	local td = { assault = { next_dispatch_t = 500 } }
	for _, bad in ipairs({ 0 / 0, math.huge, -30 }) do
		T.eq(CW.apply(td, bad), 0)
	end
	T.eq(CW.apply(td, nil), 0)
	T.eq(td.assault.next_dispatch_t, 500)
end)
