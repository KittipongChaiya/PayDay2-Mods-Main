-- All Perk Decks Active - applier module
--
-- The heart of the mod. Walks every perk deck defined in tweak data and acquires
-- each of its upgrades through the game's own UpgradesManager, under this mod's
-- private identifier, so that the upgrades are "active" exactly as if you owned
-- and had fully invested in every deck.
--
-- Why this approach (verified against the decompiled game source):
--
--   * UpgradesManager._global.aquired and PlayerManager._global.upgrades are
--     RUNTIME-ONLY. Neither is written by save(). So acquiring upgrades here can
--     never contaminate the savegame, and the mod must re-apply on every load.
--
--   * PlayerManager:aquire_upgrade uses math.max on a LEVEL index, and
--     :aquire_incremental_upgrade uses +1. The game already merges upgrade values
--     correctly; there is nothing to merge by hand. We only decide WHICH upgrades
--     get acquired, not how their values combine.
--
--   * Acquiring an upgrade the game (or a previous pass) already holds would push
--     an incremental upgrade's level too high. 22 perk-deck upgrades are
--     incremental. So we only ever acquire an id that NOBODY currently holds, and
--     we release our copies before the game re-acquires the same id (see hooks.lua).
--
--   * Deck list, tiers, upgrade ids and multi-choice branches are all read from
--     tweak_data at runtime. No deck id, upgrade id, or count is hardcoded, so
--     decks added by future updates (and DLC/Copycat/Leech decks) are handled
--     automatically.

local APDA = _G.AllPerkDecksActive
if not APDA then
	log("[All Perk Decks Active] core module missing; applier not loaded.")
	return
end

-- Ledger of upgrade ids this mod currently holds under APDA.IDENTIFIER. Used so
-- remove_all() releases exactly what it acquired and nothing else.
APDA._acquired = APDA._acquired or {}

-- True only when every manager and tweak-data table the applier touches exists.
-- Called before any acquisition so the mod is a silent no-op during early boot
-- or if the game's data layout is unexpectedly incomplete.
function APDA:is_ready()
	return managers ~= nil
		and managers.upgrades ~= nil
		and managers.dlc ~= nil
		and tweak_data ~= nil
		and tweak_data.skilltree ~= nil
		and type(tweak_data.skilltree.specializations) == "table"
		and tweak_data.upgrades ~= nil
		and type(tweak_data.upgrades.definitions) == "table"
end

-- Decides whether acquisition is allowed in the current network context.
-- Defaults to "always" (apply_in_multiplayer = true). When restricted, we apply
-- only when not in a live session, or when hosting a private lobby.
function APDA:multiplayer_ok()
	if self.settings.apply_in_multiplayer then
		return true
	end

	if not managers.network or not managers.network:session() then
		-- Offline / main menu: safe to apply.
		return true
	end

	local is_host = Network and Network.is_server and Network:is_server()
	local is_private = Global and Global.game_settings and Global.game_settings.permission == "private"

	return (is_host and is_private) and true or false
end

-- Combined gate: is the mod on, is the environment ready, and is the network
-- context permitted.
function APDA:should_apply()
	return self.settings.enabled and self:is_ready() and self:multiplayer_ok()
end

-- An upgrade definition is applicable only if the player owns any DLC it is
-- locked behind. UpgradesManager:aquire refuses DLC-locked upgrades (and logs an
-- error + stack dump), so we filter them out quietly beforehand.
function APDA:_dlc_ok(definition)
	if definition.dlc and not managers.dlc:is_dlc_unlocked(definition.dlc) then
		return false
	end
	return true
end

-- Acquire one upgrade id if, and only if, it is safe to do so:
--   * the definition exists (never crash on ids removed by a future update),
--   * the player owns its DLC,
--   * nobody currently holds it (prevents incremental double-counting and makes
--     re-application idempotent).
-- Returns true if the upgrade was newly acquired by this call.
function APDA:_acquire_one(id)
	local upgrades = managers.upgrades

	local definition = tweak_data.upgrades.definitions[id]
	if not definition then
		self:debug("skip (no such upgrade definition): " .. tostring(id))
		return false
	end

	if not self:_dlc_ok(definition) then
		self:debug("skip (DLC locked): " .. tostring(id))
		return false
	end

	-- aquired(id) with no identifier is true if ANY source holds it (the equipped
	-- deck, a skill, a prior pass, or us). If held, leave it alone.
	if upgrades:aquired(id) then
		return false
	end

	-- Record the id before acquiring: UpgradesManager:aquire sets its own
	-- reference entry before dispatching to the category handler, so even if a
	-- handler errors partway, remove_all must still be able to release it.
	self._acquired[id] = true

	-- pcall so a single misbehaving upgrade definition can never abort the whole
	-- pass or crash the game.
	local ok, err = pcall(function()
		upgrades:aquire(id, false, self.IDENTIFIER)
	end)

	if not ok then
		self:log("Error acquiring upgrade '" .. tostring(id) .. "': " .. tostring(err))
		return false
	end

	return true
end

-- Acquire every id in an upgrade list (a tier's `upgrades` or a multi-choice
-- branch's `upgrades`). Nil-safe.
function APDA:_acquire_list(list)
	if type(list) ~= "table" then
		return 0
	end

	local count = 0
	for _, id in ipairs(list) do
		if self:_acquire_one(id) then
			count = count + 1
		end
	end
	return count
end

-- Release every upgrade this mod acquired, under our identifier only. Because
-- UpgradesManager reference-counts by identifier, this cannot remove an upgrade
-- the base game still holds under its own identifier; the underlying upgrade is
-- only truly unacquired when we were its last holder.
function APDA:remove_all()
	if not managers or not managers.upgrades then
		self._acquired = {}
		return
	end

	local upgrades = managers.upgrades
	local removed = 0

	for id in pairs(self._acquired) do
		-- Only unaquire if the definition still exists and our identifier really
		-- holds it, so a data change between apply and remove cannot crash us.
		if tweak_data.upgrades.definitions[id] and upgrades:aquired(id, self.IDENTIFIER) then
			local ok, err = pcall(function()
				upgrades:unaquire(id, self.IDENTIFIER)
			end)
			if ok then
				removed = removed + 1
			else
				self:log("Error releasing upgrade '" .. tostring(id) .. "': " .. tostring(err))
			end
		end
	end

	self._acquired = {}

	if removed > 0 then
		self:debug("Released " .. removed .. " upgrade(s).")
	end
end

-- Walk every deck and acquire all of its upgrades. Always starts from a clean
-- slate (remove_all) so the operation is fully idempotent and incremental
-- upgrades can never accumulate across repeated applies.
function APDA:apply_all()
	-- Clean slate first, regardless of enabled state.
	self:remove_all()

	if not self.settings.enabled then
		self:debug("Disabled; not applying.")
		return
	end

	if not self:is_ready() then
		self:debug("Environment not ready; will apply on the next hook.")
		return
	end

	if not self:multiplayer_ok() then
		self:log("Skipped: current lobby is not permitted by the multiplayer setting.")
		return
	end

	local specializations = tweak_data.skilltree.specializations
	local acquired = 0
	local decks = 0
	local skipped_dlc_decks = 0

	-- ipairs over the array of decks. Every deck is an array of tier tables (with
	-- named keys such as `dlc` appended after the array part); each tier carries
	-- `upgrades` and optionally `multi_choice` (a list of branches, each with its
	-- own `upgrades`). The `not aquired(id)` guard inside _acquire_one makes the
	-- shared tier-2/tier-4 table references (identical across all decks) collapse
	-- to a single acquisition automatically.
	for tree, deck in ipairs(specializations) do
		-- Respect deck-level DLC ownership, mirroring set_current_specialization.
		-- Granting a deck the player does not own could reference unloaded DLC
		-- content and risks multiplayer desync, so skip the whole deck quietly.
		if deck.dlc and not managers.dlc:is_dlc_unlocked(deck.dlc) then
			skipped_dlc_decks = skipped_dlc_decks + 1
			self:debug("Skipping locked DLC deck " .. tostring(tree) .. " (dlc: " .. tostring(deck.dlc) .. ")")
		else
			decks = decks + 1
			for _, tier_data in ipairs(deck) do
				acquired = acquired + self:_acquire_list(tier_data.upgrades)

				local multi_choice = tier_data.multi_choice
				if type(multi_choice) == "table" then
					for _, branch in ipairs(multi_choice) do
						acquired = acquired + self:_acquire_list(branch.upgrades)
					end
				end
			end
		end
	end

	-- setup_current_weapon() is called by UpgradesManager:aquire on every
	-- acquisition; that is the game's own behavior and is harmless in the menu.
	self:log(string.format(
		"Applied %d extra perk-deck upgrade(s) across %d deck(s)%s.",
		acquired,
		decks,
		skipped_dlc_decks > 0 and (" (" .. skipped_dlc_decks .. " locked DLC deck(s) skipped)") or ""
	))
end

return APDA
