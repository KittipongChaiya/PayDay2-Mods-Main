-- Civilian Intelligence :: lever 5 -- how hard a shout lands
--
-- The one lever that is not a rescheduled callback. It brackets
-- CivilianLogicSurrender._delayed_intimidate_clbk and scales the submission that one
-- shout confers, which is what makes compliance vary by personality and fear instead
-- of being identical and instant for every civilian.
--
-- This is also where invariant I6 becomes engine state: the multiplier is floored at
-- 1/max_shouts_to_comply in mind/decide.lua, and the arithmetic below is what turns
-- that floor into an actual guarantee about how many shouts are needed.

local CI = _G.CivilianIntelligence
local U = CI.util

local SB = {}
CI.submission = SB

-- CivilianLogicSurrender._delayed_intimidate_clbk adds
--   amount * char_tweak.submission_intimidate
-- to my_data.submission_meter. Vanilla's numbers make one shout max the meter for
-- everyone, which is why every civilian complies identically and instantly.
--
-- A pre/post bracket scales exactly the gain that shout conferred: capture the meter
-- before, and afterwards replace the delta with a scaled one. That needs no
-- knowledge of the tweak values and cannot drift if they change.
--
-- Two bounds make this safe: the meter never ends below where it started (a shout
-- can never UNDO earlier compliance) and never above the vanilla ceiling.

local baselines = setmetatable({}, { __mode = "k" })

-- Capture the meter, and the gain vanilla is ABOUT to confer.
--
-- The original implementation measured the delta afterwards, which is wrong because
-- vanilla clips: `submission_meter = math.min(submission_max, meter + adj)`
-- (civilianlogicsurrender.lua:379). With submission_intimidate at 120 against a max
-- of 60..120, one shout always saturates, so the observed delta is (max - before)
-- rather than the intended amount. Scaling THAT by 1/N produces a geometric series --
-- 0.5, 0.75, 0.875 ... -- which approaches the ceiling without reaching it, while
-- compliance requires submission_meter/submission_max >= 0.95
-- (civilianlogicsurrender.lua:622). The documented "this many shouts always works"
-- guarantee was therefore unachievable at any setting.
--
-- The intended gain is `amount * char_tweak.submission_intimidate`, and the hook has
-- both: _delayed_intimidate_clbk's params are {data, amount, aggressor_unit}. Taking
-- it from there makes N shouts reach the ceiling exactly, and needs no assumption
-- about the tweak values themselves.
function SB.capture_submission(my_data, data, amount)
	if type(my_data) ~= "table" then return false end

	local before = U.num(my_data.submission_meter, nil)
	if before == nil then return false end

	local per_shout = U.num(U.get(data, "char_tweak", "submission_intimidate"), nil)
	local scale = U.num(amount, 1)

	baselines[my_data] = {
		before = before,
		intended = per_shout and per_shout * scale or nil,
	}
	return true
end

function SB.scale_submission(my_data, intent)
	if type(my_data) ~= "table" or type(intent) ~= "table" then return false end

	local captured = baselines[my_data]
	baselines[my_data] = nil
	if captured == nil then return false end

	local before = captured.before
	local after = U.num(my_data.submission_meter, nil)
	if after == nil then return false end

	-- Prefer the intended gain; fall back to the observed delta only when the tweak
	-- did not supply one, in which case scaling is approximate but still bounded.
	local gain = captured.intended or (after - before)
	if gain <= 0 then return false end

	local mul = U.clamp(intent.compliance_mul, 0, 4)
	local ceiling = U.num(my_data.submission_max, nil)

	local scaled = before + gain * mul
	if scaled < before then scaled = before end          -- a shout never undoes compliance
	if ceiling and scaled > ceiling then scaled = ceiling end

	-- Never award more than vanilla would have: this lever exists to make compliance
	-- vary, not to make intimidation stronger than the base game's.
	if scaled > after then scaled = after end

	my_data.submission_meter = scaled
	return true
end
