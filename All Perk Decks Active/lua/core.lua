-- All Perk Decks Active - core module
--
-- Owns the mod namespace, persistent settings, and logging. This file is loaded
-- exactly once by bootstrap.lua. It touches no game state; the applier and hook
-- modules build on top of it.

-- Guard against double-load: if a previous require already created the namespace,
-- keep it (preserves runtime state such as the acquired-upgrade ledger).
if _G.AllPerkDecksActive then
	return _G.AllPerkDecksActive
end

local APDA = {}
_G.AllPerkDecksActive = APDA

-- Human-readable tag used for every log line.
APDA.LOG_TAG = "[All Perk Decks Active]"

-- The identifier string every upgrade this mod acquires is filed under, inside
-- UpgradesManager._global.aquired[id]. It must be unique and must NOT collide
-- with any string the base game uses (see UpgradesManager.AQUIRE_STRINGS and the
-- "SpecializationTree<n>" / "SpecializationChoice<n>" identifiers built from it).
-- Sharing an identifier with the deck system would corrupt its reference count
-- and silently strip upgrades on the next deck switch.
APDA.IDENTIFIER = "AllPerkDecksActive"

-- Absolute path to this mod's private settings file. SavePath is provided by
-- SuperBLT and already points at the per-mods save directory with correct
-- separators for the platform.
APDA.SETTINGS_FILE = (SavePath or "") .. "all_perk_decks_active.json"

-- Default settings. apply_in_multiplayer defaults to true because the user opted
-- to apply everywhere; the toggle is still exposed so it can be restricted later.
APDA.DEFAULT_SETTINGS = {
	enabled = true,
	apply_in_multiplayer = true,
	verbose_logging = false,
}

APDA.settings = APDA.settings or {}

-- Shallow-copy defaults so callers can read settings before load() runs.
for key, value in pairs(APDA.DEFAULT_SETTINGS) do
	if APDA.settings[key] == nil then
		APDA.settings[key] = value
	end
end

-- log(message) always prints; the game's log window and the BLT log file both
-- receive it. Used sparingly for lifecycle events (apply counts, errors).
function APDA:log(message)
	log(self.LOG_TAG .. " " .. tostring(message))
end

-- debug(message) only prints when verbose_logging is on. Used for per-upgrade
-- tracing that would otherwise flood the log.
function APDA:debug(message)
	if self.settings.verbose_logging then
		self:log("(debug) " .. tostring(message))
	end
end

-- Load settings from disk, falling back to defaults on any error (missing file,
-- corrupt JSON, partial data). Unknown keys are ignored; missing keys keep their
-- default so upgrading the mod never breaks an old settings file.
function APDA:load_settings()
	local defaults = self.DEFAULT_SETTINGS
	local loaded = nil

	local file = io.open(self.SETTINGS_FILE, "r")
	if file then
		local contents = file:read("*all")
		file:close()

		if contents and contents ~= "" and json and json.decode then
			local ok, result = pcall(json.decode, contents)
			if ok and type(result) == "table" then
				loaded = result
			else
				self:log("Could not parse settings file; using defaults.")
			end
		end
	end

	for key, default_value in pairs(defaults) do
		local value = loaded and loaded[key]
		if type(value) == type(default_value) then
			self.settings[key] = value
		else
			self.settings[key] = default_value
		end
	end
end

-- Persist current settings. Failures are logged but never raised; a mod that
-- cannot write its options file must not crash the game.
function APDA:save_settings()
	if not (json and json.encode) then
		self:log("JSON encoder unavailable; settings not saved.")
		return
	end

	local ok, encoded = pcall(json.encode, self.settings)
	if not ok or not encoded then
		self:log("Could not encode settings; not saved.")
		return
	end

	local file = io.open(self.SETTINGS_FILE, "w")
	if not file then
		self:log("Could not open settings file for writing: " .. tostring(self.SETTINGS_FILE))
		return
	end

	file:write(encoded)
	file:close()
end

return APDA
