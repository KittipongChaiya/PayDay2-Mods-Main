-- Objective Intelligence Highlight :: adapter extension point

local mock = _G.__OIH_mock
local T = _G.__OIH_T

local function fresh()
	mock.install_engine()
	local OIH = mock.fresh()
	mock.load("const.lua")
	mock.load("log.lua")
	mock.load("core/guard.lua")
	mock.load("adapters/api.lua")
	OIH.log:set_level(OIH.log.TRACE)
	OIH.adapters.clear()
	mock.clear_log()
	return OIH
end

local function candidates()
	return {
		a = { key = "a", category = "secondary", exposed = true },
		b = { key = "b", category = "primary", exposed = true },
	}
end

T.test("v1.0.0 ships with no adapters registered", function()
	local OIH = fresh()
	T.eq(OIH.adapters.count(), 0, "the generic system stands alone")
end)

T.test("refine is a no-op when nothing is registered", function()
	local OIH = fresh()
	local input = candidates()
	local output = OIH.adapters.refine(input, {})
	T.eq(output, input, "same table returned untouched")
	T.eq(output.a.category, "secondary", "unchanged")
end)

T.test("registration validates its arguments", function()
	local OIH = fresh()
	T.falsy(OIH.adapters.register(nil, { resolve = function() end }), "nil id rejected")
	T.falsy(OIH.adapters.register("", { resolve = function() end }), "empty id rejected")
	T.falsy(OIH.adapters.register("x", nil), "missing definition rejected")
	T.falsy(OIH.adapters.register("x", {}), "definition without resolve rejected")
	T.falsy(OIH.adapters.register("x", { resolve = "not a function" }), "non-function resolve rejected")
	T.eq(OIH.adapters.count(), 0, "nothing registered")
end)

T.test("register and unregister are idempotent", function()
	local OIH = fresh()
	T.truthy(OIH.adapters.register("one", { resolve = function() end }), "registered")
	T.truthy(OIH.adapters.register("one", { resolve = function() end }), "re-registering replaces")
	T.eq(OIH.adapters.count(), 1, "still one adapter")
	T.truthy(OIH.adapters.unregister("one"), "unregistered")
	T.falsy(OIH.adapters.unregister("one"), "unregistering twice is a no-op")
	T.eq(OIH.adapters.count(), 0, "none left")
end)

T.test("an adapter can drop a candidate", function()
	local OIH = fresh()
	OIH.adapters.register("dropper", { resolve = function() return { a = { drop = true } } end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(output.a, nil, "dropped")
	T.truthy(output.b, "the other candidate survives")
end)

T.test("an adapter can re-categorise a candidate", function()
	local OIH = fresh()
	OIH.adapters.register("recat", { resolve = function() return { a = { category = "primary" } } end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(output.a.category, "primary", "re-categorised")
	T.eq(output.a.refined_by, "recat", "attribution recorded")
end)

T.test("an adapter cannot introduce a candidate the generic pass did not find", function()
	local OIH = fresh()
	OIH.adapters.register("inventor", { resolve = function()
		return { ghost = { category = "primary" } }
	end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(output.ghost, nil, "unknown key ignored")
	T.eq(T.count(output), 2, "candidate set unchanged in size")
end)

T.test("an adapter cannot make an unexposed target exposed", function()
	local OIH = fresh()
	OIH.adapters.register("spoiler", { resolve = function()
		return { a = { category = "primary", exposed = true } }
	end })
	local input = candidates()
	input.a.exposed = false
	local output = OIH.adapters.refine(input, {})
	T.falsy(output.a.exposed, "exposure is not adapter-writable")
	T.eq(output.a.category, "primary", "the permitted part of the verdict still applied")
end)

T.test("an unknown category is rejected", function()
	local OIH = fresh()
	OIH.adapters.register("bad", { resolve = function() return { a = { category = "nonsense" } } end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(output.a.category, "secondary", "original category kept")
end)

T.test("an adapter that raises is ignored and does not stop the others", function()
	local OIH = fresh()
	OIH.adapters.register("aaa_boom", { resolve = function() error("adapter exploded") end })
	OIH.adapters.register("zzz_good", { resolve = function() return { b = { drop = true } } end })
	local output = OIH.adapters.refine(candidates(), {})
	T.truthy(output.a, "unaffected candidate survives")
	T.eq(output.b, nil, "the working adapter still ran")
end)

T.test("an adapter returning junk is ignored", function()
	local OIH = fresh()
	OIH.adapters.register("junk", { resolve = function() return "not a table" end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(T.count(output), 2, "candidate set untouched")
end)

T.test("an adapter returning nil is a valid no-opinion answer", function()
	local OIH = fresh()
	OIH.adapters.register("quiet", { resolve = function() return nil end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(T.count(output), 2, "nothing changed")
end)

T.test("a malformed verdict for a real candidate is ignored", function()
	local OIH = fresh()
	OIH.adapters.register("sloppy", { resolve = function() return { a = "drop it" } end })
	local output = OIH.adapters.refine(candidates(), {})
	T.truthy(output.a, "candidate survives a malformed verdict")
end)

T.test("adapters run in sorted id order so the outcome is deterministic", function()
	local OIH = fresh()
	local order = {}
	OIH.adapters.register("zebra", { resolve = function() order[#order + 1] = "zebra" end })
	OIH.adapters.register("alpha", { resolve = function() order[#order + 1] = "alpha" end })
	OIH.adapters.refine(candidates(), {})
	T.eq(order[1], "alpha", "sorted first")
	T.eq(order[2], "zebra", "sorted second")
end)

T.test("a later adapter sees an earlier adapter's result", function()
	local OIH = fresh()
	OIH.adapters.register("a_first", { resolve = function() return { a = { category = "escape" } } end })
	OIH.adapters.register("b_second", { resolve = function(ctx)
		return { a = { drop = true } }
	end })
	local output = OIH.adapters.refine(candidates(), {})
	T.eq(output.a, nil, "the second adapter's drop won")
end)

T.test("the context is passed through to resolve", function()
	local OIH = fresh()
	local seen
	OIH.adapters.register("peek", { resolve = function(ctx) seen = ctx end })
	OIH.adapters.refine(candidates(), { level_id = "branchbank" })
	T.eq(seen.level_id, "branchbank", "context delivered")
end)

T.test("refine tolerates a malformed candidate set", function()
	local OIH = fresh()
	OIH.adapters.register("any", { resolve = function() return {} end })
	T.eq(OIH.adapters.refine(nil, {}), nil, "nil passes straight through")
	T.eq(OIH.adapters.refine("nonsense", {}), "nonsense", "wrong type passes straight through")
end)
