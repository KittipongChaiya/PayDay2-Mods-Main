-- Adaptive Assault Director :: module loader. Idempotent. dofile is the ONLY
-- file-loading primitive PAYDAY 2's mod environment provides (repo commit
-- 22effe7) -- and the smoke test greps this file to keep it that way, so do
-- not name the forbidden alternative even in a comment.

if _G.AdaptiveAssaultDirector and _G.AdaptiveAssaultDirector._loaded then
	return
end

_G.AdaptiveAssaultDirector = _G.AdaptiveAssaultDirector or {}

local AAD = _G.AdaptiveAssaultDirector
AAD.version = "0.1.0"
AAD._loaded = true

local root = ModPath

dofile(root .. "lua/core/util.lua")
dofile(root .. "lua/core/log.lua")
dofile(root .. "lua/config.lua")
dofile(root .. "lua/core/budget.lua")
dofile(root .. "lua/core/session.lua")
dofile(root .. "lua/director/tension.lua")
dofile(root .. "lua/director/levers.lua")
dofile(root .. "lua/director/snapshot.lua")
dofile(root .. "lua/runtime/controller.lua")
dofile(root .. "lua/runtime/hooks.lua")
dofile(root .. "lua/selftest.lua")

AAD.log.set_level(AAD.config.get("log_level"))
