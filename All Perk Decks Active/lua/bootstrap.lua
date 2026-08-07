-- All Perk Decks Active - bootstrap
--
-- Entry point named in mod.txt. SuperBLT runs this once, immediately after the
-- game requires lib/managers/skilltreemanager.lua, so the SkillTreeManager class
-- exists and its methods can be hooked. Loads the mod's modules in dependency
-- order and kicks off an initial apply.
--
-- ModPath is the SuperBLT-provided absolute path to this mod's folder.

local mod_path = ModPath

-- Load core first (namespace + settings + logging), then the modules that build
-- on it. dofile is used (not require) so paths are explicit and independent of
-- the game's package search paths.
dofile(mod_path .. "lua/core.lua")

local APDA = _G.AllPerkDecksActive
if not APDA then
	log("[All Perk Decks Active] Failed to initialize core module; aborting load.")
	return
end

-- Remember where we live, for later loads (localization, menu json) that happen
-- outside this scope.
APDA.MOD_PATH = mod_path

-- Load persisted settings before anything reads them.
APDA:load_settings()

dofile(mod_path .. "lua/applier.lua")
dofile(mod_path .. "lua/hooks.lua")
dofile(mod_path .. "lua/menu.lua")

APDA:log("Loaded v1.0.0. enabled=" .. tostring(APDA.settings.enabled)
	.. ", apply_in_multiplayer=" .. tostring(APDA.settings.apply_in_multiplayer))

-- Attempt an initial apply now. If the managers are not ready yet this is a
-- harmless no-op; the SkillTreeManager:load hook will apply once state is ready.
APDA:apply_all()
