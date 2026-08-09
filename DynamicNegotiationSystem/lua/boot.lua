-- Dynamic Negotiation System :: gameplay entry point
--
-- Hooked onto lib/setups/gamesetup, which loads early enough that GroupAIStateBase,
-- GroupAIStateBesiege and TradeManager all exist by the time this runs -- so the
-- capability probe sees the real surface and every hook can be installed here, once.
--
-- Note what is NOT here: there is no GameSetup:update hook. The mod is entirely
-- event-driven, riding vanilla's own assault-cycle boundaries, so it has nothing
-- to do on a frame where nothing happened.

-- Guarded: this is the outermost layer, and the only one that was not. Every hook
-- body, engine read and lever below is wrapped, but a raise during bootstrap escapes
-- through dofile into the BLT hook runner while lib/setups/gamesetup is loading --
-- taking the game's startup with it rather than the mod's.
local ok, err = pcall(dofile, ModPath .. "lua/init.lua")
if not ok then
	local engine_log = rawget(_G, "log")
	if type(engine_log) == "function" then
		engine_log("[DNS] FATAL: bootstrap failed: " .. tostring(err))
	end
	return
end

local DNS = _G.DynamicNegotiation
if DNS and DNS.hooks then
	DNS.hooks.install(_G)
end
