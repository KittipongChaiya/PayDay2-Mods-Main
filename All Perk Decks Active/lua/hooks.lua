-- All Perk Decks Active - hooks module
--
-- Wires the applier into the game. This file is loaded by bootstrap.lua, which
-- runs immediately after lib/managers/skilltreemanager.lua is required, so the
-- SkillTreeManager class table already exists and its methods can be hooked.
--
-- Strategy (see applier.lua for the reasoning): whenever the base game acquires
-- or releases perk-deck upgrades, it does so under its own "SpecializationTree<n>"
-- / "SpecializationChoice<n>" identifiers. To keep our private copies from
-- overlapping the game's on the same id at acquire time (which would double-count
-- incremental upgrades), we release everything just BEFORE those functions run and
-- re-apply everything just AFTER:
--
--     SkillTreeManager:load                          -> POST: apply (boot/load)
--     SkillTreeManager:set_current_specialization    -> PRE: remove, POST: apply
--     SkillTreeManager:_increase_specialization_tier -> PRE: remove, POST: apply
--     SkillTreeManager:set_specialization_choice     -> PRE: remove, POST: apply
--
-- Because apply_all() begins with remove_all(), the mod's at-rest state is always
-- correct and fully idempotent, no matter how often these fire.

local APDA = _G.AllPerkDecksActive
if not APDA then
	log("[All Perk Decks Active] core module missing; hooks not registered.")
	return
end

-- Guard against registering the same hooks twice if this file is ever required
-- more than once in a session.
if APDA._hooks_registered then
	return
end
APDA._hooks_registered = true

-- Unique hook ids, namespaced to this mod to avoid clashing with other mods that
-- hook the same functions.
local POST_LOAD = "AllPerkDecksActive_SkillTreeManager_load"
local PRE_SET_SPEC = "AllPerkDecksActive_SkillTreeManager_set_current_specialization_pre"
local POST_SET_SPEC = "AllPerkDecksActive_SkillTreeManager_set_current_specialization_post"
local PRE_INC_TIER = "AllPerkDecksActive_SkillTreeManager_increase_tier_pre"
local POST_INC_TIER = "AllPerkDecksActive_SkillTreeManager_increase_tier_post"
local PRE_SET_CHOICE = "AllPerkDecksActive_SkillTreeManager_set_choice_pre"
local POST_SET_CHOICE = "AllPerkDecksActive_SkillTreeManager_set_choice_post"

-- After a savegame load, the base game has re-acquired the equipped deck's
-- upgrades. Apply ours on top of everything else. We do not pre-hook load: at
-- that point we hold nothing, so there is nothing to release.
Hooks:PostHook(SkillTreeManager, "load", POST_LOAD, function(self)
	APDA:apply_all()
end)

-- Switching the equipped deck: the game unacquires the old deck and acquires the
-- new one. Release ours first so the new deck's incremental upgrades are not
-- stacked on top of copies we were holding, then re-apply.
Hooks:PreHook(SkillTreeManager, "set_current_specialization", PRE_SET_SPEC, function(self, tree)
	APDA:remove_all()
end)
Hooks:PostHook(SkillTreeManager, "set_current_specialization", POST_SET_SPEC, function(self, tree)
	APDA:apply_all()
end)

-- Buying the next tier of the equipped deck: the game acquires that tier's
-- upgrades. Those ids may currently be held by us (the equipped deck's not-yet
-- unlocked tiers are "ours" until unlocked), so release first, then re-apply.
Hooks:PreHook(SkillTreeManager, "_increase_specialization_tier", PRE_INC_TIER, function(self, tree)
	APDA:remove_all()
end)
Hooks:PostHook(SkillTreeManager, "_increase_specialization_tier", POST_INC_TIER, function(self, tree)
	APDA:apply_all()
end)

-- Changing a multi-choice branch on the equipped deck: the game swaps which
-- branch's upgrades are acquired. Same treatment.
Hooks:PreHook(SkillTreeManager, "set_specialization_choice", PRE_SET_CHOICE, function(self, tree, tier, new_choice_index)
	APDA:remove_all()
end)
Hooks:PostHook(SkillTreeManager, "set_specialization_choice", POST_SET_CHOICE, function(self, tree, tier, new_choice_index)
	APDA:apply_all()
end)

APDA:log("Hooks registered on SkillTreeManager.")
