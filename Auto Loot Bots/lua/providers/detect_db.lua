-- Auto Loot Bots :: known teammate-AI mods (v5.7)
--
-- DATA ONLY. No logic lives here, so adding a mod is a data change that cannot
-- introduce a bug -- the same shape as Enhanced Police AI's compat_db.
--
-- WHAT THIS LIST IS FOR, and what it is emphatically not for. It exists so the
-- log can say "you have Better Bots installed" instead of leaving a player to
-- work out why two mods are arguing over the same bot. It is NOT an authority on
-- what those mods do: nobody here has audited their source, and the severities
-- below are assigned by category.
--
-- WHICH IS WHY A CURATED ENTRY CAN NEVER DISABLE ANYTHING. The strongest thing an
-- entry can do is withdraw the two DEPRECATED capabilities (`assist` and
-- `escort`), which are off by default and which nobody should be relying on. It
-- cannot touch `retreat` or `regroup` -- if a guess in this table could stop bots
-- getting out of the open, a wrong guess would get people killed for no better
-- reason than that somebody typed a folder name here. A test enforces the cap.
--
-- REAL DELEGATION REQUIRES REGISTRATION. A detected mod gets a log line and
-- nothing else. Auto Loot Bots cannot hand a bot to something with no on_suspend
-- callback and no heartbeat -- there would be no way to give the bot back. A mod
-- author who wants delegation calls register_provider; see docs/COMBAT-API.md.
--
--   id          the mod folder name in mods/, or a global symbol to probe for
--   label       what to call it in the log
--   kind        "folder" (a directory in mods/) or "global" (a _G symbol)
--   overlap     which capabilities it is believed to overlap; used ONLY to decide
--               whether a deprecated behaviour should quietly step aside
--   note        why it is listed

local ALB = _G.AutoLootBots

ALB.provider_detect_db = ALB.provider_detect_db or {}
local DB = ALB.provider_detect_db

DB.ENTRIES = {
	{
		id = "Better Bots",
		label = "Better Bots",
		kind = "folder",
		overlap = { "engage", "target_selection", "advanced_positioning",
			"assist", "escort" },
		note = "overhauls player-team AI combat behaviour",
	},
	{
		id = "BotWeapons",
		label = "Bot Weapons",
		kind = "folder",
		overlap = {},
		note = "changes bot loadouts, not bot decisions",
	},
	{
		id = "Keepers",
		label = "Keepers",
		kind = "folder",
		overlap = { "engage", "escort" },
		note = "extends teammate AI behaviour and following",
	},
	{
		id = "Restoration Mod",
		label = "Restoration Mod",
		kind = "folder",
		overlap = { "engage", "target_selection" },
		note = "large gameplay overhaul that touches AI on both sides",
	},
	{
		id = "Streamlined Heisting",
		label = "Streamlined Heisting",
		kind = "folder",
		overlap = { "engage" },
		note = "rebalances AI behaviour broadly",
	},
}

-- Every capability a detected mod may cause Auto Loot Bots to step aside from.
--
-- This is the cap the header describes, expressed as data so the test can read it
-- rather than infer it. Note what is absent: `retreat` and `regroup` are NOT here
-- and must never be, because a wrong guess in the table above would then stop bots
-- getting out of the open.
DB.WITHDRAWABLE = { assist = true, escort = true }

return DB
