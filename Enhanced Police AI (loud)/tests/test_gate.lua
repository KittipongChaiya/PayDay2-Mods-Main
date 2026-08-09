-- Enhanced Police AI :: the activation gate
--
-- The mod's central promise is that it does nothing outside an assault being
-- pressed. The gate is where that promise is kept, so it is tested as a truth
-- table rather than by example: every condition is checked in isolation against an
-- otherwise-active state, so a condition that stops being enforced fails here
-- immediately instead of silently widening the mod's reach.

local T = _G.__EPA_T
local mock = _G.__EPA_mock

local function fresh(engine_opts)
	mock.fresh_epa()
	mock.install_engine(engine_opts)
	mock.load("log.lua")
	mock.load("core/util.lua")
	mock.load("config.lua")
	_G.EnhancedPoliceAI.config.reset()
	mock.load("core/capabilities.lua")
	mock.load("core/session.lua")
	mock.load("runtime/controller.lua")
	_G.EnhancedPoliceAI.session.reset_session()
	return _G.EnhancedPoliceAI
end

-- A state that satisfies every gate condition; each test breaks exactly one.
local function active_state(opts)
	opts = opts or {}
	opts.phase = opts.phase or "sustain"
	return mock.besiege_state(mock.besiege_class(), opts)
end

T.test("an assault being pressed opens the gate", function()
	local EPA = fresh()
	local ok, reason = EPA.controller.gate(active_state())
	T.truthy(ok, "the gate opens: " .. tostring(reason))
end)

T.test("the gate is open in build and sustain only", function()
	local EPA = fresh()
	for _, phase in ipairs({ "build", "sustain" }) do
		T.truthy(EPA.controller.gate(active_state({ phase = phase })),
			"phase '" .. phase .. "' is an assault being pressed")
	end
	for _, phase in ipairs({ "anticipation", "fade" }) do
		local ok, reason = EPA.controller.gate(active_state({ phase = phase }))
		T.falsy(ok, "phase '" .. phase .. "' is not an assault being pressed")
		T.truthy(tostring(reason):find(phase, 1, true), "the reason names the phase")
	end
end)

T.test("an inactive assault task keeps the gate shut", function()
	local EPA = fresh()
	local state = active_state()
	state._task_data.assault.active = nil
	T.falsy(EPA.controller.gate(state), "control and regroup are not assaults")
end)

T.test("stealth keeps the gate shut even if everything else says assault", function()
	local EPA = fresh()
	T.falsy(EPA.controller.gate(active_state({ whisper_mode = true })))
end)

T.test("a heist that has not gone loud keeps the gate shut", function()
	local EPA = fresh()
	T.falsy(EPA.controller.gate(active_state({ weapons_hot = false })))
end)

T.test("disabled AI keeps the gate shut", function()
	local EPA = fresh()
	T.falsy(EPA.controller.gate(active_state({ ai_enabled = false })))
end)

T.test("a client never opens the gate", function()
	local EPA = fresh({ is_server = false })
	local ok, reason = EPA.controller.gate(active_state())
	T.falsy(ok, "clients run nothing")
	T.truthy(tostring(reason):find("client", 1, true))
end)

T.test("the master switch keeps the gate shut", function()
	local EPA = fresh()
	EPA.config.set("enabled", false)
	T.falsy(EPA.controller.gate(active_state()))
end)

T.test("a blown cycle fuse keeps the gate shut for the rest of the session", function()
	local EPA = fresh()
	for _ = 1, EPA.session.FAULT_LIMIT do EPA.session.note_fault("cycle") end
	local ok, reason = EPA.controller.gate(active_state())
	T.falsy(ok)
	T.truthy(tostring(reason):find("fuse", 1, true) or tostring(reason):find("fault", 1, true))
end)

T.test("a malformed or absent state is refused rather than crashing", function()
	local EPA = fresh()
	T.falsy(EPA.controller.gate(nil))
	T.falsy(EPA.controller.gate({}))
	T.falsy(EPA.controller.gate("not a state"))
	T.falsy(EPA.controller.gate({ _task_data = {} }), "a state without an assault task")
end)

T.test("the gate records why it is shut, for the selftest and the log", function()
	local EPA = fresh()
	EPA.controller.gate(active_state({ phase = "anticipation" }))
	T.truthy(EPA.session.gate_reason:find("anticipation", 1, true))
	T.falsy(EPA.session.active)

	EPA.controller.gate(active_state())
	T.truthy(EPA.session.active, "and records that it is open")
end)

T.test("closing the gate after it was open is observable", function()
	local EPA = fresh()
	EPA.controller.gate(active_state())
	T.truthy(EPA.session.active)

	EPA.controller.gate(active_state({ phase = "fade" }))
	T.falsy(EPA.session.active, "the transition to dormant is recorded")
end)
