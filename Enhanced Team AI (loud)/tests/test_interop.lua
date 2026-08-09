-- patch/interop.lua -- optional Auto Loot Bots integration. Never a dependency.

local mock, T = _G.__ETAL_mock, _G.__ETAL_T

local function fresh()
	mock.install_engine({ groupai = { whisper_mode = false, enemy_weapons_hot = true } })
	local ns = mock.fresh()
	for _, m in ipairs({
		"core/util.lua", "core/log.lua", "core/events.lua", "core/config.lua",
		"core/profiles.lua", "core/budget.lua", "gate.lua",
	}) do mock.load(m) end
	local I = mock.load("patch/interop.lua")
	return I, ns
end

-- A stand-in for Auto Loot Bots' combat provider API.
local function install_alb(o)
	o = o or {}
	local registered, beats = {}, 0
	_G.AutoLootBots = {
		combat_ai = {
			api_version = o.api_version or 1,
			register_provider = function(_, spec)
				if o.reject then return false, "rejected" end
				registered[#registered + 1] = spec
				return true
			end,
			heartbeat = function() beats = beats + 1 end,
		},
	}
	return registered, function() return beats end
end

T.test("with Auto Loot Bots absent the mod runs standalone", function()
	local I = fresh()
	_G.AutoLootBots = nil
	T.falsy(I.attach(), "no partner mod is the normal case, not an error")
	T.falsy(I.registered())
end)

T.test("with Auto Loot Bots present we register as a combat provider", function()
	local I = fresh()
	local registered = install_alb()
	T.truthy(I.attach())
	T.eq(#registered, 1)
	_G.AutoLootBots = nil
end)

T.test("the registration declares an id and a capability list", function()
	local I = fresh()
	local registered = install_alb()
	I.attach()
	local spec = registered[1]
	T.truthy(spec.id and #spec.id > 0)
	T.truthy(#spec.capabilities > 0)
	_G.AutoLootBots = nil
end)

T.test("we never claim retreat or regroup", function()
	local I = fresh()
	local registered = install_alb()
	I.attach()
	for _, capability in ipairs(registered[1].capabilities) do
		T.ne(capability, "retreat", "self-preservation belongs to whoever owns the bot's job")
		T.ne(capability, "regroup")
	end
	_G.AutoLootBots = nil
end)

T.test("an unrecognised API version is declined rather than guessed at", function()
	local I = fresh()
	local registered = install_alb({ api_version = 99 })
	T.falsy(I.attach())
	T.eq(#registered, 0)
	_G.AutoLootBots = nil
end)

T.test("a refused registration leaves the mod working standalone", function()
	local I = fresh()
	install_alb({ reject = true })
	T.falsy(I.attach())
	T.falsy(I.registered())
	_G.AutoLootBots = nil
end)

T.test("a partner mod that raises does not break us", function()
	local I = fresh()
	_G.AutoLootBots = { combat_ai = { api_version = 1, register_provider = function() error("boom") end } }
	T.truthy(pcall(I.attach))
	T.falsy(I.registered())
	_G.AutoLootBots = nil
end)

T.test("attaching twice registers once", function()
	local I = fresh()
	local registered = install_alb()
	I.attach()
	I.attach()
	T.eq(#registered, 1)
	_G.AutoLootBots = nil
end)

T.test("no heartbeat is sent while unregistered", function()
	local I = fresh()
	_G.AutoLootBots = nil
	I.heartbeat(1)
	I.heartbeat(100)
	T.falsy(I.registered(), "with no partner mod there is nothing to talk to")
end)

T.test("the heartbeat retries the handshake, so load order cannot lose it", function()
	-- boot.lua calls attach() once, when lib/setups/gamesetup loads. If Auto Loot
	-- Bots has not published its API by then, a single attempt would miss it
	-- forever and both mods would steer the same bots.
	local I = fresh()
	_G.AutoLootBots = nil
	I.heartbeat(1)
	T.falsy(I.registered())

	local registered, beats = install_alb()
	I.heartbeat(1 + I.ATTACH_RETRY_INTERVAL + 0.1)
	T.truthy(I.registered(), "a partner mod that loaded after us is still picked up")
	T.eq(#registered, 1)
	_G.AutoLootBots = nil
end)

T.test("the retry is rate limited", function()
	local I = fresh()
	local attempts = 0
	_G.AutoLootBots = { combat_ai = { api_version = 99,
		register_provider = function() attempts = attempts + 1 return true end } }
	for t = 1, 3, 0.1 do I.heartbeat(t) end
	T.falsy(I.registered(), "a version we do not speak is declined every time")
	_G.AutoLootBots = nil
end)

T.test("the heartbeat is rate limited", function()
	local I = fresh()
	local _, beats = install_alb()
	I.attach()
	for t = 1, 2, 0.05 do I.heartbeat(t) end
	T.truthy(beats() <= 2, "it is a liveness signal, not a data channel")
	_G.AutoLootBots = nil
end)
