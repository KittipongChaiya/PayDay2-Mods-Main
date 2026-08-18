-- Objective Intelligence Highlight :: bootstrap
--
-- Loaded (idempotently) from both hook entry points -- boot.lua on the game setup
-- and menu.lua on the menu manager -- so the mod is fully initialised whichever
-- runs first. Creates the single global namespace, loads every module in
-- dependency order, then loads persisted settings.
--
-- Load order matters only where a module captures another at load time (most take
-- a local reference to a sibling at the top of the file). Everything below that
-- point is referenced at call time.

if _G.ObjectiveIntel and _G.ObjectiveIntel._loaded then
	return
end

_G.ObjectiveIntel = _G.ObjectiveIntel or {}
local OIH = _G.ObjectiveIntel

OIH.VERSION = "1.0.4"
OIH.mod_path = OIH.mod_path or ModPath

local failed = {}

local function load_module(rel)
	local ok, err = pcall(dofile, OIH.mod_path .. "lua/" .. rel)
	if not ok then
		failed[#failed + 1] = rel
		-- The logger may not exist yet, so this one message goes out raw.
		local sink = rawget(_G, "log") or print
		sink("[Objective Intelligence Highlight] FATAL: could not load " ..
			tostring(rel) .. ": " .. tostring(err))
	end
end

-- foundation
load_module("const.lua")             -- shared vocabulary; no dependencies
load_module("log.lua")               -- levelled logger
load_module("core/guard.lua")        -- failure containment
load_module("config.lua")            -- settings schema, validation, persistence
load_module("core/events.lua")       -- queued event bus

-- mission analysis
load_module("mission/graph.lua")     -- element index
load_module("mission/reachability.lua") -- significance walk
load_module("mission/state.lua")     -- objective mirror

-- decision
load_module("classify/interaction.lua") -- pickup / consumer / neutral
load_module("classify/category.lua")    -- category resolution
load_module("policy/visibility.lua")    -- what the player may see
load_module("registry.lua")             -- tracked target set
load_module("adapters/api.lua")         -- extension point

-- presentation
load_module("present/palette.lua")   -- category colours
load_module("present/contour.lua")   -- outline path
load_module("present/waypoint.lua")  -- HUD marker path
load_module("present/presenter.lua") -- dispatch between the two

-- orchestration
load_module("controller.lua")
load_module("core/hooks.lua")
load_module("selftest.lua")

if #failed > 0 then
	OIH._loaded = false
	return
end

OIH.config:load()
OIH.log:info("v%s loaded", OIH.VERSION)

-- Re-apply immediately when a setting changes, so the options menu is live rather
-- than taking effect at the next objective transition.
OIH.config:on_change("controller", function()
	if OIH.controller:is_active() then
		OIH.controller:mark_dirty("settings changed")
	end
end)

OIH.hooks:subscribe(OIH.controller)

OIH._loaded = true
