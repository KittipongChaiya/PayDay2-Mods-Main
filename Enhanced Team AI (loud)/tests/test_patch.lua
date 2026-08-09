-- patch/apply.lua -- the only module allowed to write to an engine table.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh(groupai_opts)
	mock.install_engine({ groupai = groupai_opts })
	local ns = mock.fresh()
	mock.load("core/util.lua")
	ns.log = mock.load("core/log.lua")
	ns.events = mock.load("core/events.lua")
	ns.config = mock.load("core/config.lua")
	mock.load("core/profiles.lua")
	ns.budget = mock.load("core/budget.lua")
	ns.gate = mock.load("gate.lua")
	local PATCH = mock.load("patch/apply.lua")
	return PATCH, ns
end

local LOUD = { whisper_mode = false, enemy_weapons_hot = true }

-- A wrapper factory that records that it ran and then calls through.
local function passthrough_factory(trace, label)
	return function(original)
		return function(...)
			trace[#trace + 1] = label
			return original(...)
		end
	end
end

T.test("nothing is registered by default", function()
	local PATCH = fresh(LOUD)
	T.eq(PATCH:count(), 0)
end)

T.test("registering does not install", function()
	local PATCH = fresh(LOUD)
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "a"))
	T.truthy(mock.fingerprints_equal(before, mock.fingerprint()),
		"declaring intent must not touch the engine")
	T.falsy(PATCH:installed())
end)

T.test("a stealth heist never writes to a single engine table", function()
	-- The headline guarantee. Register everything, run the gate through a whole
	-- stealth heist, and prove the engine is byte-for-byte untouched.
	local PATCH, ns = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "a"))
	PATCH:register("CopLogicAttack", "_update_cover", passthrough_factory({}, "b"))

	for t = 1, 200 do
		ns.gate:evaluate(t)
		if ns.gate:is_open() then PATCH:install() end
	end

	T.falsy(PATCH:installed(), "the patches were never installed")
	local ok, differing = mock.fingerprints_equal(before, mock.fingerprint())
	T.truthy(ok, "an engine function was replaced during stealth: " .. tostring(differing))
end)

T.test("install replaces the registered slots once the gate opens", function()
	local PATCH = fresh(LOUD)
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "a"))
	PATCH:install()
	T.truthy(PATCH:installed())
	T.falsy(mock.fingerprints_equal(before, mock.fingerprint()), "the slot should now be ours")
end)

T.test("install only touches the slots that were registered", function()
	local PATCH = fresh(LOUD)
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "a"))
	PATCH:install()
	T.eq(mock.fingerprint()["CopLogicAttack._update_cover"], before["CopLogicAttack._update_cover"],
		"an unregistered slot is left alone")
end)

T.test("the wrapper calls through to the original", function()
	local PATCH = fresh(LOUD)
	local trace = {}
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory(trace, "ours"))
	PATCH:install()
	mock.clear_calls()
	_G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})
	T.eq(trace[1], "ours", "our wrapper ran")
	T.eq(mock.call_count("TeamAILogicIdle._get_priority_attention"), 1, "and so did the original")
end)

T.test("the wrapper preserves the original's multiple return values", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "ours"))
	PATCH:install()

	local pick = mock.attention({ mock_slot = 3 })
	local data = mock.logic_data({ vanilla_pick = pick })
	local a, b, c = _G.TeamAILogicIdle._get_priority_attention(data, {})
	T.eq(a, pick, "the attention object comes back")
	T.eq(b, 3, "so does the priority slot")
	T.eq(c, pick.reaction, "and the reaction")
end)

T.test("a foreign patch installed before us is still called", function()
	local PATCH = fresh(LOUD)
	local trace = {}
	-- Another mod got there first.
	local vanilla = _G.TeamAILogicIdle._get_priority_attention
	_G.TeamAILogicIdle._get_priority_attention = function(...)
		trace[#trace + 1] = "other_mod"
		return vanilla(...)
	end

	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory(trace, "ours"))
	PATCH:install()
	mock.clear_calls()
	_G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})

	T.eq(table.concat(trace, ","), "ours,other_mod", "we wrap them, and they still run")
	T.eq(mock.call_count("TeamAILogicIdle._get_priority_attention"), 1, "vanilla runs at the bottom")
end)

T.test("installing twice does not double-wrap", function()
	local PATCH = fresh(LOUD)
	local trace = {}
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory(trace, "ours"))
	PATCH:install()
	PATCH:install()
	_G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})
	T.eq(#trace, 1, "a second install must be a no-op, not a second layer")
end)

T.test("a slot whose table does not exist is skipped, not fatal", function()
	local PATCH = fresh(LOUD)
	PATCH:register("SomeClassFromAnotherGameVersion", "method", passthrough_factory({}, "x"))
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "ours"))
	PATCH:install()
	T.truthy(PATCH:installed(), "the rest of the mod still installs")
	T.eq(PATCH:failed_count(), 1, "and the miss is counted, not hidden")
end)

T.test("a slot whose field is missing is skipped", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "no_such_function", passthrough_factory({}, "x"))
	PATCH:install()
	T.eq(PATCH:failed_count(), 1)
	T.eq(_G.TeamAILogicIdle.no_such_function, nil, "we do not invent an engine function")
end)

T.test("a wrapper factory that raises leaves the slot untouched", function()
	local PATCH = fresh(LOUD)
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function() error("bad factory") end)
	PATCH:install()
	T.eq(mock.fingerprint()["TeamAILogicIdle._get_priority_attention"],
		before["TeamAILogicIdle._get_priority_attention"],
		"a broken wrapper must not leave the engine holding nil")
end)

T.test("an error inside our wrapper still returns the original's result", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function(original)
		return function(...)
			error("our logic is broken")
			return original(...)
		end
	end)
	PATCH:install()

	local pick = mock.attention({ mock_slot = 2 })
	local data = mock.logic_data({ vanilla_pick = pick })
	local ok, a, b = pcall(_G.TeamAILogicIdle._get_priority_attention, data, {})
	T.truthy(ok, "a bug in the mod must never propagate into the engine")
	T.eq(a, pick, "the bot still gets vanilla's answer")
	T.eq(b, 2)
end)

T.test("restore puts the original back when we are still the outermost wrapper", function()
	local PATCH = fresh(LOUD)
	local before = mock.fingerprint()
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "ours"))
	PATCH:install()
	PATCH:restore()
	T.truthy(mock.fingerprints_equal(before, mock.fingerprint()), "the engine is as we found it")
	T.falsy(PATCH:installed())
end)

T.test("restore leaves the slot alone if another mod wrapped us afterwards", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "ours"))
	PATCH:install()

	local ours = _G.TeamAILogicIdle._get_priority_attention
	_G.TeamAILogicIdle._get_priority_attention = function(...) return ours(...) end
	local layered = _G.TeamAILogicIdle._get_priority_attention

	PATCH:restore()
	T.eq(_G.TeamAILogicIdle._get_priority_attention, layered,
		"unhooking from the middle of a chain would break the mod on top of us")
end)

T.test("installing on the loud_opened event needs no polling", function()
	local PATCH, ns = fresh({ whisper_mode = true, enemy_weapons_hot = false })
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", passthrough_factory({}, "ours"))
	PATCH:listen()
	ns.gate:register_listener()
	T.falsy(PATCH:installed())
	mock.groupai():_go_loud()
	T.truthy(PATCH:installed(), "the first alarm installs the patches, and nothing else does")
end)

T.test("the containment layer preserves a four-argument call", function()
	local PATCH = fresh(LOUD)
	local seen
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function(original)
		return function(a, b, c, d)
			seen = { a = a, b = b, c = c, d = d }
			return original(a, b, c, d)
		end
	end)
	PATCH:install()
	local data, objects, fn = mock.logic_data({}), {}, function() end
	_G.TeamAILogicIdle._get_priority_attention(data, objects, fn, true)
	T.eq(seen.a, data)
	T.eq(seen.c, fn)
	T.eq(seen.d, true, "TeamAILogicDisabled's fourth argument must survive containment")
end)

T.test("the containment layer preserves three return values", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function()
		return function() return "one", "two", "three" end
	end)
	PATCH:install()
	local a, b, c = _G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})
	T.eq(a, "one") T.eq(b, "two") T.eq(c, "three")
	T.eq(select("#", _G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})), 3)
end)

T.test("a return value of nil in the middle is not swallowed", function()
	local PATCH = fresh(LOUD)
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function()
		return function() return "first", nil, "third" end
	end)
	PATCH:install()
	local a, b, c = _G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {})
	T.eq(a, "first")
	T.eq(b, nil)
	T.eq(c, "third", "a nil hole must not shorten the result list")
end)

T.test("a call wider than the fast path is still handled correctly", function()
	-- Defensive: no seam this mod registers takes more than four arguments, but
	-- an engine change must degrade to slow-and-correct, never to silently
	-- dropping an argument.
	local PATCH = fresh(LOUD)
	local widest
	PATCH:register("TeamAILogicIdle", "_get_priority_attention", function(original)
		return function(...) widest = select("#", ...) return original(...) end
	end)
	PATCH:install()
	_G.TeamAILogicIdle._get_priority_attention(mock.logic_data({}), {}, nil, true, "fifth", "sixth")
	T.eq(widest, 6, "every argument reaches the replacement")
end)

T.test("the hot path allocates no argument table", function()
	local PATCH = fresh(LOUD)
	-- The mock's default sentinel records every call into a table, so measure
	-- against a plain original: what is under test is the containment layer.
	_G.CopLogicAttack._chk_wants_to_take_cover = function() return false end
	PATCH:register("CopLogicAttack", "_chk_wants_to_take_cover", function(original)
		return function(data, my_data) return original(data, my_data) end
	end)
	PATCH:install()
	local fn = _G.CopLogicAttack._chk_wants_to_take_cover
	local data, my_data = mock.logic_data({}), {}

	collectgarbage("collect")
	local before = collectgarbage("count")
	for _ = 1, 20000 do fn(data, my_data) end
	local per_call = ((collectgarbage("count") - before) * 1024) / 20000
	collectgarbage("collect")
	T.truthy(per_call < 64, string.format(
		"%.1f bytes per call: this runs every frame per bot from TeamAILogicAssault.update", per_call))
end)
