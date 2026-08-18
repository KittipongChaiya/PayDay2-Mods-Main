-- Objective Intelligence Highlight :: visibility policy

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("config.lua")
	mock.load("policy/visibility.lua")
	return OIH
end

local CAT

local function candidate(overrides)
	local base = { category = CAT.PRIMARY, exposed = true, completed = false }
	for k, v in pairs(overrides or {}) do base[k] = v end
	return base
end

T.test("an exposed, enabled, in-category target is visible", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local visible, reason = OIH.visibility.evaluate(candidate())
	T.truthy(visible, "visible")
	T.eq(reason, nil, "no rejection reason")
end)

T.test("the master switch hides everything", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("enabled", false)
	local visible, reason = OIH.visibility.evaluate(candidate())
	T.falsy(visible, "hidden")
	T.eq(reason, OIH.const.REJECT.DISABLED, "reported as disabled")
end)

T.test("an unclassified candidate is never shown", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	-- Built directly rather than through the helper: `{ category = nil }` is an
	-- empty table in Lua, so an override cannot express "remove this field".
	local visible, reason = OIH.visibility.evaluate({ exposed = true, completed = false })
	T.falsy(visible, "hidden")
	T.eq(reason, OIH.const.REJECT.NO_CATEGORY, "reported as unclassified")
end)

T.test("an unexposed target stays hidden by default", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local visible, reason = OIH.visibility.evaluate(candidate({ exposed = false }))
	T.falsy(visible, "future objectives are not revealed")
	T.eq(reason, OIH.const.REJECT.NOT_EXPOSED, "reported as unexposed")
end)

T.test("the spoiler switch reveals unexposed targets", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("reveal_unexposed", true)
	T.truthy(OIH.visibility.evaluate(candidate({ exposed = false })), "revealed on request")
end)

T.test("turning off collectibles hides only collectibles", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("highlight_collectibles", false)
	local visible, reason = OIH.visibility.evaluate(candidate({ category = CAT.COLLECTIBLE }))
	T.falsy(visible, "collectible hidden")
	T.eq(reason, OIH.const.REJECT.CATEGORY_OFF, "reported as a category switch")
	T.truthy(OIH.visibility.evaluate(candidate({ category = CAT.PRIMARY })), "objectives unaffected")
end)

T.test("turning off objectives hides every objective category but not collectibles", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("highlight_objectives", false)
	for _, category in ipairs({ CAT.PRIMARY, CAT.SECONDARY, CAT.OPTIONAL, CAT.ESCAPE }) do
		T.falsy(OIH.visibility.evaluate(candidate({ category = category })), category .. " hidden")
	end
	T.truthy(OIH.visibility.evaluate(candidate({ category = CAT.COLLECTIBLE })), "collectibles unaffected")
end)

T.test("body bags are filtered by their own switch, not by category", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local body = candidate({ category = CAT.COLLECTIBLE, is_body_bag = true })

	local visible, reason = OIH.visibility.evaluate(body)
	T.falsy(visible, "hidden by default")
	T.eq(reason, OIH.const.REJECT.BODY_BAG, "reported as its own rule")

	OIH.config:set("highlight_body_bags", true)
	T.truthy(OIH.visibility.evaluate(body), "shown on request")
end)

T.test("dropped bags are filtered by their own switch", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local thrown = candidate({ category = CAT.COLLECTIBLE, is_dropped_bag = true })

	local visible, reason = OIH.visibility.evaluate(thrown)
	T.falsy(visible, "hidden by default")
	T.eq(reason, OIH.const.REJECT.DROPPED_BAG, "reported as its own rule")

	OIH.config:set("highlight_dropped_bags", true)
	T.truthy(OIH.visibility.evaluate(thrown), "shown on request")
end)

T.test("the carry filters do not touch anything that is not a bag", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	T.truthy(OIH.visibility.evaluate(candidate({ category = CAT.COLLECTIBLE })), "ordinary collectible")
	T.truthy(OIH.visibility.evaluate(candidate({ category = CAT.PRIMARY })), "objective target")
end)

T.test("turning collectibles off still outranks the carry filters", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("highlight_collectibles", false)
	OIH.config:set("highlight_body_bags", true)
	local visible, reason = OIH.visibility.evaluate(
		candidate({ category = CAT.COLLECTIBLE, is_body_bag = true }))
	T.falsy(visible, "hidden")
	T.eq(reason, OIH.const.REJECT.CATEGORY_OFF, "the broader switch is reported")
end)

T.test("completed targets are hidden until asked for", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local visible, reason = OIH.visibility.evaluate(candidate({ category = CAT.COMPLETED, completed = true }))
	T.falsy(visible, "hidden by default")
	T.eq(reason, OIH.const.REJECT.CATEGORY_OFF, "governed by its own switch")

	OIH.config:set("show_completed", true)
	T.truthy(OIH.visibility.evaluate(candidate({ category = CAT.COMPLETED, completed = true })), "shown on request")
end)

T.test("the master switch outranks the spoiler switch", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	OIH.config:set("enabled", false)
	OIH.config:set("reveal_unexposed", true)
	local visible, reason = OIH.visibility.evaluate(candidate({ exposed = false }))
	T.falsy(visible, "still hidden")
	T.eq(reason, OIH.const.REJECT.DISABLED, "master switch reported first")
end)

T.test("a malformed candidate is rejected, not fatal", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	T.falsy(OIH.visibility.evaluate(nil), "nil candidate")
	T.falsy(OIH.visibility.evaluate("nonsense"), "wrong type")
end)

T.test("chain analysis is gated unless the spoiler switch is on", function()
	local OIH = fresh()
	T.truthy(OIH.visibility.require_enabled_chain(), "enabled-only walk by default")
	OIH.config:set("reveal_unexposed", true)
	T.falsy(OIH.visibility.require_enabled_chain(), "full walk when revealing")
end)

T.test("an injected settings reader is honoured", function()
	local OIH = fresh()
	CAT = OIH.const.CATEGORY
	local stub = { get = function(_, key) return key ~= "enabled" end }
	local visible, reason = OIH.visibility.evaluate(candidate(), stub)
	T.falsy(visible, "stub settings applied")
	T.eq(reason, OIH.const.REJECT.DISABLED, "stub's master switch respected")
end)
