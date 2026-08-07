-- Auto Loot Bots :: unit tests for the host-only network sync wrapper (v4 core)
local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function setup(opts)
	opts = opts or {}
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("net/sync.lua")
	local ALB = _G.AutoLootBots
	local sent = {}
	if opts.with_session ~= false then
		_G.managers.network = {
			session = function(_self)
				return {
					send_to_peers_synched = function(_s, name, ...)
						sent[#sent + 1] = { name = name, args = { ... } }
					end,
				}
			end,
		}
	end
	if opts.host == false then
		_G.Network = { is_server = function() return false end }
	end
	return ALB.sync, sent
end

T.test("is_host reflects Network:is_server()", function()
	local SY = setup()
	T.truthy(SY.is_host())
	local SY2 = setup({ host = false })
	T.falsy(SY2.is_host())
end)

T.test("available is true when the session send API is present", function()
	local SY = setup()
	T.truthy(SY.available())
end)

T.test("available is false when there is no network session", function()
	local SY = setup({ with_session = false })
	T.falsy(SY.available())
end)

T.test("broadcast on the host sends the event with its args and returns true", function()
	local SY, sent = setup()
	local ok = SY.broadcast("sync_unit_event_id_16", "unit_x", "timer_gui", 2)
	T.truthy(ok)
	T.eq(#sent, 1)
	T.eq(sent[1].name, "sync_unit_event_id_16")
	T.eq(sent[1].args[1], "unit_x")
	T.eq(sent[1].args[2], "timer_gui")
	T.eq(sent[1].args[3], 2)
end)

T.test("broadcast on a client is a no-op and returns false", function()
	local SY, sent = setup({ host = false })
	local ok = SY.broadcast("sync_x", 1)
	T.falsy(ok)
	T.eq(#sent, 0)
end)

T.test("broadcast returns false when there is no session", function()
	local SY = setup({ with_session = false })
	T.falsy(SY.broadcast("sync_x", 1))
end)

T.test("broadcast swallows a throwing send and returns false", function()
	mock.fresh_alb(); mock.install_engine(); mock.load("logging/core.lua"); mock.load("log.lua"); mock.load("net/sync.lua")
	_G.managers.network = {
		session = function(_self)
			return { send_to_peers_synched = function() error("net down") end }
		end,
	}
	local SY = _G.AutoLootBots.sync
	T.falsy(SY.broadcast("sync_x", 1))
end)

T.test("broadcast rejects an empty event name", function()
	local SY, sent = setup()
	T.falsy(SY.broadcast(""))
	T.eq(#sent, 0)
end)
