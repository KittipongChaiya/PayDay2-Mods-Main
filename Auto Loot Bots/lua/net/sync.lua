-- Auto Loot Bots :: host-only network sync wrapper (v4 core)
--
-- The single most important multiplayer rule for bot automation: bots are
-- simulated only on the host, so every world change a bot causes (a spawned
-- deployable, an unjammed drill, a moved bag) must be *explicitly* replicated to
-- clients or they desync. This module is the one guarded choke point for that --
-- a thin wrapper over `managers.network:session():send_to_peers_synched(...)` --
-- so every v4 module broadcasts through the same audited, feature-detected path
-- instead of scattering raw engine calls. It never sends from a client and never
-- throws.
--
-- Pure logic under test: the session and host gate are injected, so the wrapper's
-- routing is verified headless; the real engine call happens only in-game.

local ALB = _G.AutoLootBots

ALB.sync = ALB.sync or {}
local SY = ALB.sync

-- The current network session, or nil if networking isn't up (single-player load,
-- early boot). Guarded: a throwing accessor yields nil, not an error.
local function session()
	local net = rawget(_G, "managers") and managers.network
	if not net or type(net.session) ~= "function" then return nil end
	local ok, s = pcall(function() return net:session() end)
	if not ok then return nil end
	return s
end

-- True when we are the lobby host (the only place bot logic and its sync run).
function SY.is_host()
	local net = rawget(_G, "Network")
	return (net and net.is_server and net:is_server()) and true or false
end

-- True when a session with the synced-broadcast API is available right now.
function SY.available()
	local s = session()
	return (s ~= nil and type(s.send_to_peers_synched) == "function") and true or false
end

-- Broadcast a synced network event to all peers. Host-only and fully guarded:
-- returns true only if the event was actually dispatched; false (a safe no-op) on
-- a client, without a session, on a bad name, or if the engine call throws.
function SY.broadcast(name, ...)
	if type(name) ~= "string" or name == "" then return false end
	if not SY.is_host() then return false end
	local s = session()
	if not s or type(s.send_to_peers_synched) ~= "function" then return false end
	local args = { ... }
	local n = select("#", ...)
	local ok, err = pcall(function() s:send_to_peers_synched(name, unpack(args, 1, n)) end)
	if not ok then
		ALB.logger:warn(ALB.logger.SUB.sync, nil, "broadcast '%s' failed: %s", name, tostring(err))
		return false
	end
	return true
end
