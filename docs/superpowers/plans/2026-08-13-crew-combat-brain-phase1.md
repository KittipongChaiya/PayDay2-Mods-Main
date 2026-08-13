# Crew Combat Brain — Phase 1 (Core Tactics) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give Auto Loot Bots a first-party combat brain: the crew elects one priority target (specials first) and focus-fires it, and idle bots take firing positions chosen from the intel layer — registered as the built-in default provider so any external combat-AI mod still takes over per capability.

**Architecture:** Three new modules under `Auto Loot Bots/lua/combat_ai/` (pure decision logic + thin engine adapters), one deliberate contract change (`alb_can_serve = true` for `engage`, `target_selection`, `advanced_positioning`), one behavior descriptor riding the existing utility-AI manager, and one surgical wrap of `TeamAILogicIdle._get_priority_attention` (the single target-selection choke point used by all team-AI logic states). No suspension code: the combat bridge deliberately stands down when the built-in provider owns `engage` (`bridge.lua:_combat_provider` returns nil for `BUILTIN_ID`), so Phase 1 never pauses logistics.

**Tech Stack:** Lua 5.1 / LuaJIT (PayDay 2 BLT mod). Test harness: `python tests/run.py` run from the `Auto Loot Bots` directory (runs the whole suite; baseline is 1147 passing).

## Global Constraints

- Spec: `docs/superpowers/specs/2026-08-13-combat-system-design.md`. Working branch: `5.7`.
- **No audits, no reflection passes.** In-game issues are fixed from playtest `[ALB]` logs only. Do not cherry-pick anything from the `mods/Auto-Loot-Bots-7.0.0` branch.
- The full suite must pass after every task: `python tests/run.py` from the `Auto Loot Bots` folder. Never mark a task complete with a failing suite.
- House style: tabs for indentation; header comment on every module explaining why it exists; every engine-facing call `pcall`-guarded or wrapped in `ALB.util.try`; every value handed to another module is a fresh table/Vector3 copy; raw engine keys (`unit:key()`) never leave a module's internals.
- Vector3 math: build vectors component-wise (`_G.Vector3(p.x + dx, p.y + dy, p.z)`) — do not rely on operator overloads, the headless mock may not implement them.
- New settings must appear in `lua/config.lua` defaults, `lua/menu.lua` callbacks, `menu/options.json` items, and `loc/english.txt` strings together — `tests/test_menu_coverage.lua` fails otherwise.
- New test files must be added to the `files` list in `tests/run_tests.lua` or they silently never run.
- Commit after every task with a `feat:`/`docs:` conventional message.

---

### Task 1: Contract — the built-in provider now serves the core combat capabilities

The registry builds ownership as "lookup with the built-in provider as the default, where the built-in can serve at all" (`registry.lua:_compute_ownership`). Flipping `alb_can_serve` for three capabilities is the entire mechanism that makes the Crew Brain the default *and* makes it yield: any eligible external claimant still wins the contest exactly as before (`BUILTIN_PRIORITY = 0` never competes).

**Files:**
- Modify: `Auto Loot Bots/lua/providers/contract.lua:52-79` (capability table) and the header comment block at lines 18-23
- Create: `Auto Loot Bots/tests/test_crew_brain.lua`
- Modify: `Auto Loot Bots/tests/run_tests.lua` (register the new test file)

**Interfaces:**
- Consumes: `CT.CAPABILITIES`, `CT.alb_can_serve(name)`, `RG:owner_of(cap)`, `RG:serves(cap)` — all existing.
- Produces: `CT.alb_can_serve("engage") == true`, same for `"target_selection"` and `"advanced_positioning"`. `suppression`, `flanking`, `combat_planning` stay `false` (Phase 3). Later tasks rely on `RG:serves("target_selection")` / `RG:serves("advanced_positioning")` answering `true` in a stock install.

- [ ] **Step 1: Write the failing tests**

Create `Auto Loot Bots/tests/test_crew_brain.lua`:

```lua
-- Auto Loot Bots :: Crew Combat Brain unit tests (v5.8)
--
-- The brain is the built-in DEFAULT, never a competitor: with no external
-- provider the core combat capabilities belong to alb_builtin, and the moment a
-- healthy external claims one it wins -- the same yield the survival
-- capabilities have honoured since v5.7. These tests pin both directions of
-- that handover, because a brain that failed to yield would break every
-- third-party combat mod the provider API exists for.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/events.lua"); mock.load("core/manager.lua")
	mock.load("core/registry.lua"); mock.load("core/blackboard.lua")
	mock.load("core/suspension.lua")
	mock.load("config.lua")
	mock.load("providers/contract.lua")
	mock.load("providers/lifecycle.lua")
	mock.load("providers/health.lua")
	mock.load("providers/registry.lua")
	return _G.AutoLootBots
end

-- Register a healthy external provider and tick it to READY, mirroring the
-- activation recipe in test_provider_failure.lua.
local function activate_external(ALB, caps)
	ALB.combat_ai:register_provider({
		id = "ext", name = "External AI", api_version = 1,
		capabilities = caps,
	})
	ALB.combat_ai:tick(0)
	ALB.combat_ai:heartbeat("ext")
	ALB.combat_ai:tick(1)
end

T.test("stock install: the built-in brain owns the core combat capabilities", function()
	local ALB = load()
	local CT = ALB.provider_contract
	ALB.combat_ai:tick(0)
	for _, cap in ipairs({ "engage", "target_selection", "advanced_positioning" }) do
		T.eq(ALB.combat_ai:owner_of(cap), CT.BUILTIN_ID,
			cap .. " must default to the built-in brain")
		T.truthy(ALB.combat_ai:serves(cap), cap .. " must be served in a stock install")
	end
end)

T.test("phase-3 capabilities stay unserved until they exist", function()
	local ALB = load()
	ALB.combat_ai:tick(0)
	for _, cap in ipairs({ "suppression", "flanking", "combat_planning" }) do
		T.eq(ALB.combat_ai:owner_of(cap), nil,
			cap .. " must stay unserved -- nothing implements it yet")
	end
end)

T.test("an external provider takes target_selection and the brain yields", function()
	local ALB = load()
	local CT = ALB.provider_contract
	activate_external(ALB, { "target_selection" })
	T.eq(ALB.combat_ai:owner_of("target_selection"), "ext")
	T.falsy(ALB.combat_ai:serves("target_selection"))
	-- Granularity: engage was not claimed, so the brain keeps it.
	T.eq(ALB.combat_ai:owner_of("engage"), CT.BUILTIN_ID)
end)

T.test("the brain takes target_selection back when the external is gone", function()
	local ALB = load()
	local CT = ALB.provider_contract
	activate_external(ALB, { "target_selection", "engage" })
	ALB.combat_ai:unregister("ext", "test teardown")
	T.eq(ALB.combat_ai:owner_of("target_selection"), CT.BUILTIN_ID)
	T.eq(ALB.combat_ai:owner_of("engage"), CT.BUILTIN_ID)
end)
```

- [ ] **Step 2: Register the test file**

In `Auto Loot Bots/tests/run_tests.lua`, find the `files` list entry `"test_provider_failure.lua"` (grep for it) and insert immediately after it:

```lua
	"test_crew_brain.lua",
```

- [ ] **Step 3: Run and verify the new tests fail**

Run from `Auto Loot Bots/`: `python tests/run.py`
Expected: the two "built-in brain owns" assertions FAIL (owner is `nil` today because `alb_can_serve` is `false`); the yield tests may pass vacuously. Suite total rises; only the new file fails.

- [ ] **Step 4: Make the contract change**

In `Auto Loot Bots/lua/providers/contract.lua`, replace the three combat entries:

```lua
	-- Combat decision making. v5.8: the Crew Combat Brain gives Auto Loot Bots a
	-- first-party implementation of the core three; an external provider that
	-- claims one still wins it outright (BUILTIN_PRIORITY never competes).
	engage               = { alb_can_serve = true,
		about = "deciding to fight, and how" },
	target_selection     = { alb_can_serve = true,
		about = "choosing and prioritising targets" },
	suppression          = { alb_can_serve = false,
		about = "suppressing fire on a position" },
	flanking             = { alb_can_serve = false,
		about = "manoeuvring around an enemy" },
	advanced_positioning = { alb_can_serve = true,
		about = "tactical cover, firing angles, sightlines" },
	combat_planning      = { alb_can_serve = false,
		about = "multi-step combat plans and squad tactics" },
```

Update the header comment at lines 18-23: it currently says "exactly four are ones this mod can perform itself, and two of those are deprecated. Everything else it has never done and will not start doing". Rewrite that paragraph to state the v5.8 reality — the Crew Combat Brain serves `engage`, `target_selection` and `advanced_positioning` as the built-in default; `suppression`, `flanking` and `combat_planning` remain unserved until they exist.

- [ ] **Step 5: Run the full suite**

Run: `python tests/run.py`
Expected: ALL tests pass, including the pre-existing 1147. If `test_contract_boundary.lua` or any provider test fails, read its assertion message — it names the exact rule — and fix the contract text, not the test, unless the test literally asserts `alb_can_serve(cap) == false` for one of the three flipped capabilities (in that case the test encodes the old architecture and is updated to the new expectation as part of this deliberate spec change).

- [ ] **Step 6: Commit**

```bash
git add "Auto Loot Bots/lua/providers/contract.lua" "Auto Loot Bots/tests/test_crew_brain.lua" "Auto Loot Bots/tests/run_tests.lua"
git commit -m "feat: built-in provider serves the core combat capabilities"
```

---

### Task 2: Targeting — pure threat scoring and focus election

**Files:**
- Create: `Auto Loot Bots/lua/combat_ai/targeting.lua`
- Create: `Auto Loot Bots/tests/test_targeting.lua`
- Modify: `Auto Loot Bots/tests/run_tests.lua` (add `"test_targeting.lua"` after `"test_crew_brain.lua"`)

**Interfaces:**
- Consumes: nothing (pure module; `_G.AutoLootBots` table only for namespace).
- Produces: `ALB.targeting` with:
  - `TG.SPECIAL_WEIGHT` — table, special-type id → weight (threat.lua type ids: `"spooc"`, `"taser"`, `"tank"`, `"medic"`, `"sniper"`, `"shield"`, `"phalanx_vip"`).
  - `TG.score(row, opts) -> number` — `row = { type = string|nil, dist = number }`, `opts = { range = number, proximity_weight = number }`. Returns `0` when `row.dist > range`.
  - `TG.elect(rows, opts) -> key|nil, score|nil` — `rows = { { key = string, type = string|nil, dist = number }, ... }`, `opts = { current = string|nil, hysteresis = number, range = number }`. Deterministic: ties break on smaller `tostring(key)`.

- [ ] **Step 1: Write the failing tests**

Create `Auto Loot Bots/tests/test_targeting.lua`:

```lua
-- Auto Loot Bots :: targeting scoring + focus election (v5.8)
--
-- Pure functions, exhaustively pinned: the focus target is what every bot's
-- trigger finger follows, so the ordering rules (specials first, closer first,
-- current holder sticky) are behaviour, not implementation detail.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("combat_ai/targeting.lua")
	return _G.AutoLootBots.targeting
end

T.test("a special outscores an ordinary enemy at the same distance", function()
	local TG = load()
	local special = TG.score({ type = "taser", dist = 1000 }, { range = 3000 })
	local plain = TG.score({ type = nil, dist = 1000 }, { range = 3000 })
	T.truthy(special > plain, "specials must be prioritised")
end)

T.test("a closer enemy of the same type outscores a farther one", function()
	local TG = load()
	local near = TG.score({ type = "tank", dist = 500 }, { range = 3000 })
	local far = TG.score({ type = "tank", dist = 2500 }, { range = 3000 })
	T.truthy(near > far, "proximity must matter")
end)

T.test("an enemy beyond range scores zero", function()
	local TG = load()
	T.eq(TG.score({ type = "tank", dist = 5000 }, { range = 3000 }), 0)
end)

T.test("election picks the highest scorer", function()
	local TG = load()
	local key = TG.elect({
		{ key = "a", type = nil, dist = 500 },
		{ key = "b", type = "spooc", dist = 1500 },
		{ key = "c", type = nil, dist = 2500 },
	}, { range = 3000 })
	T.eq(key, "b", "the cloaker must win over closer ordinary enemies")
end)

T.test("election returns nil when every enemy is out of range", function()
	local TG = load()
	local key = TG.elect({ { key = "a", dist = 9000 } }, { range = 3000 })
	T.eq(key, nil)
end)

T.test("the current focus is sticky against a marginal rival", function()
	local TG = load()
	-- Two identical specials: without hysteresis the tie-break decides; with the
	-- current holder set, the holder must keep the job.
	local rows = {
		{ key = "a", type = "tank", dist = 1000 },
		{ key = "b", type = "tank", dist = 1000 },
	}
	T.eq(TG.elect(rows, { range = 3000 }), "a", "tie must break deterministically")
	T.eq(TG.elect(rows, { range = 3000, current = "b", hysteresis = 1.3 }), "b",
		"the incumbent must survive a tie")
end)

T.test("a decisively better rival still takes focus from the incumbent", function()
	local TG = load()
	local key = TG.elect({
		{ key = "old", type = nil, dist = 2500 },
		{ key = "new", type = "spooc", dist = 400 },
	}, { range = 3000, current = "old", hysteresis = 1.3 })
	T.eq(key, "new", "hysteresis must not glue focus to a stale target")
end)

T.test("scoring never raises on a malformed row", function()
	local TG = load()
	local ok = pcall(function()
		TG.score({}, {})
		TG.elect({ {} }, {})
	end)
	T.truthy(ok, "malformed rows must degrade, not raise")
end)
```

Register `"test_targeting.lua"` in `tests/run_tests.lua` after `"test_crew_brain.lua"`.

- [ ] **Step 2: Run and verify failure**

Run: `python tests/run.py`
Expected: FAIL — `combat_ai/targeting.lua` does not exist (`mock.load` errors).

- [ ] **Step 3: Implement the module**

Create `Auto Loot Bots/lua/combat_ai/targeting.lua`:

```lua
-- Auto Loot Bots :: targeting -- threat scoring and crew focus fire (v5.8)
--
-- The pure half of the Crew Combat Brain's target selection. Everything here is
-- plain values in, plain values out: no engine, no state, so the ordering rules
-- that decide what the whole crew shoots at can be pinned in a headless test.
--
-- WHY FOCUS FIRE. Vanilla team AI picks targets per bot, so four bots spread
-- damage over four cops and every special survives long enough to do its trick.
-- Concentrating the crew on one elected target -- specials first -- is the
-- single highest-value tactical change available without touching how the
-- engine actually shoots.
--
-- The engine-facing half (the attention-selection hook) is installed by
-- TG.install() in a later section of this file -- see Task 4.

local ALB = _G.AutoLootBots

ALB.targeting = ALB.targeting or {}
local TG = ALB.targeting

-- Special-type weights, keyed by the tweak-table ids managers/threat.lua
-- reports. Ordered by how urgently the crew must delete each one: a cloaker or
-- taser removes a player from the fight outright; a medic undoes the crew's
-- work; a sniper and dozer are raw damage; shields are mostly a nuisance the
-- crew shoots around.
TG.SPECIAL_WEIGHT = {
	spooc = 100, taser = 95, tank = 90, medic = 85, sniper = 80,
	phalanx_vip = 70, shield = 60,
}
TG.BASE_WEIGHT = 10

-- Score one enemy row: { type = string|nil, dist = number }.
-- Out of range scores 0 -- an enemy the crew cannot usefully engage is not a
-- candidate, however special it is.
function TG.score(row, opts)
	if type(row) ~= "table" then return 0 end
	opts = opts or {}
	local range = opts.range or 3000
	local dist = tonumber(row.dist) or range
	if dist > range then return 0 end
	local weight = TG.SPECIAL_WEIGHT[row.type] or TG.BASE_WEIGHT
	local proximity = 1 - (dist / range)
	return weight + proximity * (opts.proximity_weight or 20)
end

-- Elect the crew focus target from enemy rows { key, type, dist }.
--
-- HYSTERESIS IS PART OF THE CONTRACT: the incumbent's score is multiplied, so
-- a rival has to beat it by a margin. Without this the focus flips between two
-- comparable enemies every scan and the crew's fire concentrates on nothing.
-- Ties break on the smaller key string so the same rows always elect the same
-- target -- a map that reshuffled would swing every bot's aim for no reason.
function TG.elect(rows, opts)
	if type(rows) ~= "table" then return nil, nil end
	opts = opts or {}
	local hysteresis = opts.hysteresis or 1.3
	local best_key, best_score
	for i = 1, #rows do
		local row = rows[i]
		if type(row) == "table" and row.key ~= nil then
			local s = TG.score(row, opts)
			if row.key == opts.current then s = s * hysteresis end
			if s > 0 then
				if not best_score or s > best_score
					or (s == best_score and tostring(row.key) < tostring(best_key)) then
					best_key, best_score = row.key, s
				end
			end
		end
	end
	return best_key, best_score
end

return TG
```

- [ ] **Step 4: Run the full suite**

Run: `python tests/run.py`
Expected: ALL pass.

- [ ] **Step 5: Commit**

```bash
git add "Auto Loot Bots/lua/combat_ai/targeting.lua" "Auto Loot Bots/tests/test_targeting.lua" "Auto Loot Bots/tests/run_tests.lua"
git commit -m "feat: targeting scoring and focus election for the crew brain"
```

---

### Task 3: Brain — the manager that elects and publishes the crew focus

**Files:**
- Create: `Auto Loot Bots/lua/combat_ai/brain.lua`
- Modify: `Auto Loot Bots/tests/test_crew_brain.lua` (append brain tests)
- Modify: `Auto Loot Bots/lua/config.lua` (four settings + three `ALB.C` constants — added here because `brain.lua` reads them; the menu wiring for them is Task 6)

**Interfaces:**
- Consumes: `ALB.targeting.elect` (Task 2), `ALB.danger.enemies()` (rows `{ pos, type, unit, key }`), `ALB.combat_ai:serves(cap)` (Task 1), `ALB.Manager.new`, `ALB.registry:register`.
- Produces: `ALB.combat_brain` with:
  - `CB:master_enabled() -> bool` — `ALB.settings.combat_brain_enabled`.
  - `CB:targeting_active() -> bool` — master AND `ALB.settings.targeting_focus_fire` AND `ALB.combat_ai:serves("target_selection")`.
  - `CB:focus() -> { key, type, score, t, pos }|nil` — fresh copy, no unit, no raw engine key.
  - `CB:focus_u_key() -> raw key|nil` — internal-only accessor for the Task 4 hook.
  - `CB:tick(t)`, `CB:on_start()`, `CB:on_stop()`.

- [ ] **Step 1: Add the settings and constants**

In `Auto Loot Bots/lua/config.lua`, in the settings table directly after the `legacy_combat_assist` block (grep `legacy_combat_assist`), add:

```lua
	-- v5.8: the Crew Combat Brain --------------------------------------------
	-- First-party combat tactics, served as the built-in default provider. An
	-- external combat-AI mod that registers still takes whatever it claims.
	combat_brain_enabled = true,     -- master switch for the built-in combat brain
	targeting_focus_fire = true,     -- crew concentrates fire on one elected target
	behavior_combat_position = true, -- bots take firing positions during a fight
	combat_brain_range = 3000,       -- focus/positioning engagement range (cm)
```

In the `ALB.C` constants table (starts `config.lua:16`), add at its end:

```lua
	-- v5.8: Crew Combat Brain tuning
	combat_focus_hysteresis = 1.3,      -- margin a rival must beat to steal focus
	combat_position_ring = 800,         -- candidate firing-position radius (cm)
	combat_position_danger_limit = 2.0, -- never elect a spot hotter than this
	combat_position_utility = 35,       -- cap: below hold_cover (45), above regroup (25)
```

- [ ] **Step 2: Write the failing tests**

Append to `Auto Loot Bots/tests/test_crew_brain.lua` (extend the existing `load()` with the two brain modules — add `mock.load("intel/danger.lua")`, `mock.load("combat_ai/targeting.lua")`, `mock.load("combat_ai/brain.lua")` at the end of its load list):

```lua
-- A stand-in threat manager, shaped like the one test_danger.lua uses.
local function fake_enemies(ALB, rows)
	ALB.threat = {
		danger_at = function() return 0 end,
		level = function() return "high" end,
		intensity = function() return 3 end,
		enemies = function() return rows end,
		specials = function() return {} end,
	}
end

local function enemy(name, etype, x)
	local u_key = mock.opaque_key(name)
	return { key = name, type = etype, pos = _G.Vector3(x, 0, 0),
		unit = { key = function() return u_key end } }
end

T.test("the brain elects the special as crew focus", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500), enemy("cloaker", "spooc", 1500) })
	ALB.combat_brain:tick(1)
	local f = ALB.combat_brain:focus()
	T.truthy(f, "a focus must be elected while targeting is active")
	T.eq(f.key, "cloaker")
	T.truthy(ALB.combat_brain:focus_u_key() ~= nil, "the hook needs the raw key")
end)

T.test("focus is a fresh copy each call and carries no unit or raw key", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(1)
	local a, b = ALB.combat_brain:focus(), ALB.combat_brain:focus()
	T.truthy(a ~= b, "each caller must get its own table")
	T.eq(a.unit, nil); T.eq(a.u_key, nil)
	a.key = "corrupted"
	T.eq(ALB.combat_brain:focus().key, "cop", "mutating a copy must change nothing")
end)

T.test("no focus without targeting: master off, feature off, or capability lost", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })

	ALB.settings.combat_brain_enabled = false
	ALB.combat_brain:tick(1)
	T.eq(ALB.combat_brain:focus(), nil, "master switch must gate the brain")

	ALB.settings.combat_brain_enabled = true
	ALB.settings.targeting_focus_fire = false
	ALB.combat_brain:tick(2)
	T.eq(ALB.combat_brain:focus(), nil, "the feature toggle must gate targeting")

	ALB.settings.targeting_focus_fire = true
	activate_external(ALB, { "target_selection" })
	ALB.combat_brain:tick(3)
	T.eq(ALB.combat_brain:focus(), nil,
		"an external owner of target_selection must silence the brain")
end)

T.test("focus clears when the enemy list empties, and on heist boundaries", function()
	local ALB = load()
	ALB.bots = ALB.bots or {}
	ALB.bots.all_bots = function() return {} end
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(1)
	T.truthy(ALB.combat_brain:focus())
	fake_enemies(ALB, {})
	ALB.combat_brain:tick(2)
	T.eq(ALB.combat_brain:focus(), nil, "a dead crowd leaves nothing to focus")
	fake_enemies(ALB, { enemy("cop", nil, 500) })
	ALB.combat_brain:tick(3)
	ALB.combat_brain:on_stop()
	T.eq(ALB.combat_brain:focus(), nil, "no focus may survive the heist")
end)
```

- [ ] **Step 3: Run and verify failure**

Run: `python tests/run.py`
Expected: FAIL — `combat_ai/brain.lua` does not exist.

- [ ] **Step 4: Implement the module**

Create `Auto Loot Bots/lua/combat_ai/brain.lua`:

```lua
-- Auto Loot Bots :: the Crew Combat Brain (v5.8)
--
-- The manager half of first-party combat tactics: once per scan it elects the
-- crew's single focus target from the enemy snapshot the intel layer already
-- pays for, and publishes it -- as plain copies -- to the targeting hook and
-- the firing-position behaviour.
--
-- IT OWNS NOTHING ANOTHER MOD CLAIMED. Every gate below re-checks the registry
-- through serves(): the moment an external provider takes target_selection the
-- brain stops electing, in the same scan, with nothing to hand back. The brain
-- has no lifecycle, no heartbeat and no suspension precisely because it holds
-- no state a failure could strand -- the entire record is one focus table.
--
-- WHY NO ENGAGE TICK. Owning `engage` as the built-in changes nothing in the
-- bridge (bridge.lua stands down for BUILTIN_ID by design), so Phase 1 never
-- pauses logistics: bots fight exactly when vanilla decides they fight, only
-- better aimed and better placed. Suspension stays a consequence of external
-- delegation, which is what keeps a stock install's loot flow untouched.

local ALB = _G.AutoLootBots

ALB.combat_brain = ALB.combat_brain or (ALB.Manager and ALB.Manager.new("combat_brain"))
	or { name = "combat_brain", enabled = true }
local CB = ALB.combat_brain

CB._focus = CB._focus or nil -- { key, u_key, type, score, t, pos }
CB._now = CB._now or 0

function CB:master_enabled()
	return (ALB.settings and ALB.settings.combat_brain_enabled) and true or false
end

function CB:targeting_active()
	if not self:master_enabled() then return false end
	if not (ALB.settings and ALB.settings.targeting_focus_fire) then return false end
	local RG = ALB.combat_ai
	if RG and RG.serves then
		local ok, serves = pcall(function() return RG:serves("target_selection") end)
		-- Fails CLOSED, unlike the survival gate: survival keeps bots alive and
		-- must run through a broken lookup; focus fire is an enhancement, and an
		-- enhancement that cannot verify its mandate stays quiet.
		if not ok or not serves then return false end
	end
	return true
end

-- The published focus: a fresh table of plain values per call, no unit and no
-- raw engine key, per the same rule the public API follows.
function CB:focus()
	local f = self._focus
	if not f then return nil end
	return {
		key = f.key, type = f.type, score = f.score, t = f.t,
		pos = f.pos and _G.Vector3(f.pos.x, f.pos.y, f.pos.z) or nil,
	}
end

-- The raw engine key of the focus target, for the attention hook ONLY. Never
-- returned through focus(): a raw key raises when sorted or concatenated, so it
-- stays inside the brain/hook seam.
function CB:focus_u_key()
	return self._focus and self._focus.u_key or nil
end

-- Mean crew position -- the reference point "close to the crew" is measured
-- from. Guarded per bot: one unreadable position costs that bot its vote, not
-- the whole centre.
function CB:_crew_centre()
	if not (ALB.bots and ALB.bots.all_bots) then return nil end
	local ok, bots = pcall(ALB.bots.all_bots)
	if not ok or type(bots) ~= "table" or #bots == 0 then return nil end
	local x, y, z, n = 0, 0, 0, 0
	for i = 1, #bots do
		local okp, p = pcall(function() return bots[i]:position() end)
		if okp and p then x, y, z, n = x + p.x, y + p.y, z + p.z, n + 1 end
	end
	if n == 0 then return nil end
	return _G.Vector3(x / n, y / n, z / n)
end

-- Project the enemy snapshot into the plain rows targeting.elect consumes.
-- With no crew on the map (headless, or everyone in custody) distance is 0:
-- every enemy is "at" the crew and type alone decides.
function CB:_gather()
	local rows = {}
	if not (ALB.danger and ALB.danger.enemies) then return rows end
	local enemies = ALB.danger.enemies()
	local centre = self:_crew_centre()
	for i = 1, #enemies do
		local e = enemies[i]
		if e and e.key and e.pos then
			local dist = 0
			if centre then
				local okd, d = pcall(function() return mvector3.distance(centre, e.pos) end)
				if okd and type(d) == "number" then dist = d end
			end
			local u_key
			if e.unit then
				local okk, k = pcall(function() return e.unit:key() end)
				if okk then u_key = k end
			end
			rows[#rows + 1] = { key = e.key, type = e.type, dist = dist,
				u_key = u_key, pos = e.pos }
		end
	end
	return rows
end

function CB:tick(t)
	self._now = t or 0
	if not self:targeting_active() then
		self._focus = nil
		return
	end
	local rows = self:_gather()
	local key, score = ALB.targeting.elect(rows, {
		current = self._focus and self._focus.key or nil,
		hysteresis = (ALB.C and ALB.C.combat_focus_hysteresis) or 1.3,
		range = (ALB.settings and ALB.settings.combat_brain_range) or 3000,
	})
	if not key then
		self._focus = nil
		return
	end
	local previous = self._focus and self._focus.key or nil
	for i = 1, #rows do
		local row = rows[i]
		if row.key == key then
			-- A fresh record every election, with a COPIED position: aliasing the
			-- snapshot's vector would let the focus drift under the positioning
			-- behaviour between scans.
			self._focus = {
				key = row.key, u_key = row.u_key, type = row.type,
				score = score, t = self._now,
				pos = row.pos and _G.Vector3(row.pos.x, row.pos.y, row.pos.z) or nil,
			}
			if previous ~= key and ALB.logger then
				ALB.logger:debug(ALB.logger.SUB.combat, nil,
					"crew focus: %s%s", tostring(key),
					row.type and (" (" .. tostring(row.type) .. ")") or "")
			end
			return
		end
	end
	self._focus = nil
end

function CB:describe()
	if not self:master_enabled() then return "crew combat brain off" end
	local f = self._focus
	if not f then return "crew combat brain idle (no focus)" end
	return string.format("focused on %s%s", tostring(f.key),
		f.type and (" [" .. tostring(f.type) .. "]") or "")
end

function CB:on_start()
	self._focus = nil
	self._now = 0
end

function CB:on_stop()
	self._focus = nil
end

if ALB.registry and ALB.registry.register then
	ALB.registry:register(CB)
end

return CB
```

- [ ] **Step 5: Run the full suite**

Run: `python tests/run.py`
Expected: ALL pass. (`test_menu_coverage` treats the four new settings as menu-less only if it runs against `lua/menu.lua` — if it fails naming the new settings, that is Task 6's deliverable arriving early: add the menu entries then, not now, ONLY if the suite genuinely blocks; otherwise leave menu work in Task 6.)

- [ ] **Step 6: Commit**

```bash
git add "Auto Loot Bots/lua/combat_ai/brain.lua" "Auto Loot Bots/lua/config.lua" "Auto Loot Bots/tests/test_crew_brain.lua"
git commit -m "feat: crew combat brain manager with focus election"
```

---

### Task 4: Targeting hook — bias vanilla target selection toward the focus

`TeamAILogicIdle._get_priority_attention` (vanilla `teamailogicidle.lua:985`) is the one function every team-AI logic state (idle:548, assault:158, travel:190, disabled:88) calls to pick a target. We wrap it: vanilla runs first, then the wrapper swaps in the focus target's attention entry when the pure decision function says to. On any error the vanilla result stands.

**Files:**
- Modify: `Auto Loot Bots/lua/combat_ai/targeting.lua` (append the hook section)
- Modify: `Auto Loot Bots/tests/test_targeting.lua` (append hook tests)

**Interfaces:**
- Consumes: `CB:targeting_active()`, `CB:focus_u_key()` (Task 3).
- Produces:
  - `TG.pick(vanilla_key, focus, opts) -> "focus"|"vanilla"` — pure. `focus = { u_key, identified = bool, reaction = number|nil, dist = number }|nil`; `opts = { react_combat = number, range = number }`.
  - `TG.install() -> bool` — wraps `TeamAILogicIdle._get_priority_attention`; idempotent; returns `false` when the class is absent (headless) without raising. Called from `core/hooks.lua` in Task 7.

- [ ] **Step 1: Write the failing tests**

Append to `Auto Loot Bots/tests/test_targeting.lua`:

```lua
T.test("pick() prefers the focus only when it is a live combat-ready attention", function()
	local TG = load()
	local opts = { react_combat = 4, range = 3000 }
	local focus = { u_key = "F", identified = true, reaction = 5, dist = 1000 }
	T.eq(TG.pick("V", focus, opts), "focus")
	T.eq(TG.pick("V", nil, opts), "vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = false, reaction = 5, dist = 1000 }, opts),
		"vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = true, reaction = 2, dist = 1000 }, opts),
		"vanilla")
	T.eq(TG.pick("V", { u_key = "F", identified = true, reaction = 5, dist = 9000 }, opts),
		"vanilla")
end)

T.test("install() declines gracefully when the engine class is absent", function()
	local TG = load()
	_G.TeamAILogicIdle = nil
	T.falsy(TG.install(), "no class, no hook, no error")
end)

T.test("the installed wrapper swaps the vanilla pick for the focus target", function()
	local TG = load()
	local ALB = _G.AutoLootBots

	-- A stand-in class with a vanilla selection that always picks V.
	local att_V = { u_key = "V", identified = true, reaction = 5 }
	local att_F = { u_key = "F", identified = true, reaction = 5,
		m_pos = _G.Vector3(0, 0, 0) }
	_G.TeamAILogicIdle = {
		_get_priority_attention = function(_data, _objects) return att_V, 3, 5 end,
	}
	_G.AIAttentionObject = { REACT_COMBAT = 4 }

	-- A stand-in brain that focuses F.
	ALB.combat_brain = {
		targeting_active = function() return true end,
		focus_u_key = function() return "F" end,
	}
	ALB.settings = ALB.settings or {}
	ALB.settings.combat_brain_range = 3000

	T.truthy(TG.install(), "the hook must install against the stand-in class")
	local data = { m_pos = _G.Vector3(0, 0, 0) }
	local best = _G.TeamAILogicIdle._get_priority_attention(data, { F = att_F, V = att_V })
	T.eq(best, att_F, "the crew focus must win the attention contest")

	-- With the brain inactive the wrapper is transparent.
	ALB.combat_brain.targeting_active = function() return false end
	best = _G.TeamAILogicIdle._get_priority_attention(data, { F = att_F, V = att_V })
	T.eq(best, att_V, "an inactive brain must change nothing")

	_G.TeamAILogicIdle = nil
	_G.AIAttentionObject = nil
end)
```

- [ ] **Step 2: Run and verify failure**

Run: `python tests/run.py`
Expected: FAIL — `TG.pick` and `TG.install` are not defined.

- [ ] **Step 3: Implement the hook section**

Append to `Auto Loot Bots/lua/combat_ai/targeting.lua` (before the final `return TG`):

```lua
--============================================================================
-- the attention hook (engine-facing)
--============================================================================
-- TeamAILogicIdle._get_priority_attention is the one choke point every team-AI
-- logic state consults to choose a target. The wrapper below lets vanilla run
-- its whole selection, then substitutes the crew focus target's attention entry
-- when -- and only when -- the pure decision says that entry is one the bot
-- could genuinely fight right now. Any error inside the override leaves the
-- vanilla answer untouched: a focus-fire bug must degrade to vanilla aim, never
-- to a bot with no target.

-- Should the bot attend the focus instead of vanilla's pick? Pure, so the
-- boundary between "enhancing aim" and "hallucinating a target" is testable:
-- the focus must be identified, at combat reaction, and inside range.
function TG.pick(vanilla_key, focus, opts)
	if type(focus) ~= "table" then return "vanilla" end
	if not focus.identified then return "vanilla" end
	local react_combat = (opts and opts.react_combat) or 0
	if not focus.reaction or focus.reaction < react_combat then return "vanilla" end
	if (tonumber(focus.dist) or math.huge) > ((opts and opts.range) or 3000) then
		return "vanilla"
	end
	return "focus"
end

-- The override body, separated from the wrapper so the wrapper's pcall guards
-- all of it. Returns the replacement attention (plus slot and reaction), or nil
-- to keep vanilla's choice.
function TG._override(data, attention_objects, best)
	local CB = ALB.combat_brain
	if not (CB and CB.targeting_active and CB:targeting_active()) then return nil end
	local focus_key = CB:focus_u_key()
	if focus_key == nil then return nil end
	if best and best.u_key == focus_key then return nil end
	local att = attention_objects and attention_objects[focus_key]
	if not att then return nil end
	local dist = 0
	if data and data.m_pos and att.m_pos then
		local okd, d = pcall(function() return mvector3.distance(data.m_pos, att.m_pos) end)
		if okd and type(d) == "number" then dist = d end
	end
	local react_combat = (rawget(_G, "AIAttentionObject")
		and _G.AIAttentionObject.REACT_COMBAT) or 4
	local choice = TG.pick(best and best.u_key, {
		u_key = focus_key,
		identified = att.identified and true or false,
		reaction = att.reaction,
		dist = dist,
	}, {
		react_combat = react_combat,
		range = (ALB.settings and ALB.settings.combat_brain_range) or 3000,
	})
	if choice ~= "focus" then return nil end
	-- Slot 1 is the highest-priority band vanilla itself uses for a visible
	-- dangerous special -- the focus target is exactly that claim.
	return att, 1, att.reaction
end

-- Wrap the engine function. Idempotent, and honest about failure: false means
-- "no hook", which the caller logs -- a silently absent hook would present as
-- focus fire that never quite seems to work.
function TG.install()
	if TG._installed then return true end
	local cls = rawget(_G, "TeamAILogicIdle")
	if type(cls) ~= "table" or type(cls._get_priority_attention) ~= "function" then
		return false
	end
	local original = cls._get_priority_attention
	cls._get_priority_attention = function(data, attention_objects, reaction_func, ...)
		local best, slot, reaction = original(data, attention_objects, reaction_func, ...)
		local ok, o_best, o_slot, o_reaction =
			pcall(TG._override, data, attention_objects, best)
		if ok and o_best then return o_best, o_slot, o_reaction end
		return best, slot, reaction
	end
	TG._installed = true
	return true
end
```

Note for the test in Step 1: `TG._installed` persists on `ALB.targeting` across `mock.load` only if `mock.fresh_alb()` was not called in between — each test calls `load()`, which resets `_G.AutoLootBots`, so each test gets a fresh uninstalled module. Do not share state between the two install tests.

- [ ] **Step 4: Run the full suite**

Run: `python tests/run.py`
Expected: ALL pass.

- [ ] **Step 5: Commit**

```bash
git add "Auto Loot Bots/lua/combat_ai/targeting.lua" "Auto Loot Bots/tests/test_targeting.lua"
git commit -m "feat: focus-fire attention hook on team AI target selection"
```

---

### Task 5: Positioning — firing positions through the behavior manager

**Files:**
- Create: `Auto Loot Bots/lua/combat_ai/positioning.lua`
- Create: `Auto Loot Bots/tests/test_combat_positioning.lua`
- Modify: `Auto Loot Bots/tests/run_tests.lua` (add `"test_combat_positioning.lua"` after `"test_targeting.lua"`)

**Interfaces:**
- Consumes: `ALB.behavior:register_behavior` + `ALB.behavior:_reposition(bot, pos, opts)` (existing), `CB:master_enabled()` / `CB:focus()` (Task 3), `ALB.danger.at/advantage_at/clear/elevated` (existing), `ALB.C.combat_position_*` (Task 3).
- Produces: `ALB.combat_positioning` with:
  - `PO.ring(center, radius, n) -> { Vector3, ... }` — pure given `_G.Vector3`; component-wise construction.
  - `PO.best_position(candidates, evaluate, opts) -> pos|nil, score|nil` — pure. `evaluate = { danger = fn(p)->number, advantage = fn(p)->number, sees_focus = fn(p)->bool }`, `opts = { danger_limit = number }`. Score: `advantage*10 - danger*5 + (sees_focus and 25 or 0)`; candidates at/above `danger_limit` are excluded; first best wins ties.
  - `PO.spot_score(pos, evaluate) -> number` — the same score for a single point (used to compare "move" vs "stay").
  - A registered behavior descriptor `id = "combat_position"`, `setting = "behavior_combat_position"`, `capability = "advanced_positioning"`.

- [ ] **Step 1: Write the failing tests**

Create `Auto Loot Bots/tests/test_combat_positioning.lua`:

```lua
-- Auto Loot Bots :: firing-position election (v5.8)
--
-- The pure half of combat positioning: given candidate points and three scalar
-- questions (how dangerous, who holds the ground, can I see the focus target),
-- pick where a bot should stand to fight. The engine half is a behaviour
-- descriptor on the existing manager and is exercised in-game, not here.

local T = _G.__ALB_T
local mock = _G.__ALB_mock

local function load()
	mock.fresh_alb()
	mock.install_engine()
	mock.load("logging/core.lua"); mock.load("log.lua")
	mock.load("core/manager.lua"); mock.load("core/registry.lua")
	mock.load("config.lua")
	mock.load("managers/behavior.lua")
	mock.load("combat_ai/positioning.lua")
	return _G.AutoLootBots.combat_positioning
end

local function P(x, y, z) return _G.Vector3(x, y or 0, z or 0) end

T.test("ring() lays n points at the requested radius", function()
	local PO = load()
	local pts = PO.ring(P(100, 100), 800, 8)
	T.eq(#pts, 8)
	for _, p in ipairs(pts) do
		local dx, dy = p.x - 100, p.y - 100
		local r = math.sqrt(dx * dx + dy * dy)
		T.truthy(math.abs(r - 800) < 1, "each point must sit on the ring")
	end
end)

T.test("a sightline to the focus beats a blind spot", function()
	local PO = load()
	local a, b = P(0, 0), P(1000, 0)
	local best = PO.best_position({ a, b }, {
		danger = function() return 0 end,
		advantage = function() return 0 end,
		sees_focus = function(p) return p.x > 500 end,
	}, { danger_limit = 2.0 })
	T.eq(best, b, "the position that can shoot must win")
end)

T.test("a hot position is excluded outright, whatever its angles", function()
	local PO = load()
	local hot, cool = P(0, 0), P(1000, 0)
	local best = PO.best_position({ hot, cool }, {
		danger = function(p) return p.x == 0 and 5 or 0.5 end,
		advantage = function(p) return p.x == 0 and 99 or 0 end,
		sees_focus = function() return true end,
	}, { danger_limit = 2.0 })
	T.eq(best, cool, "no firing angle is worth standing in the open")
end)

T.test("no acceptable candidate means no move", function()
	local PO = load()
	local best = PO.best_position({ P(0, 0), P(1, 1) }, {
		danger = function() return 9 end,
		advantage = function() return 0 end,
		sees_focus = function() return true end,
	}, { danger_limit = 2.0 })
	T.eq(best, nil)
end)

T.test("the descriptor is registered on the behaviour manager", function()
	load()
	local BH = _G.AutoLootBots.behavior
	T.truthy(BH._by_id["combat_position"], "combat_position must be registered")
	T.eq(BH._by_id["combat_position"].capability, "advanced_positioning")
	T.eq(BH._by_id["combat_position"].setting, "behavior_combat_position")
end)
```

Register `"test_combat_positioning.lua"` in `tests/run_tests.lua` after `"test_targeting.lua"`.

- [ ] **Step 2: Run and verify failure**

Run: `python tests/run.py`
Expected: FAIL — `combat_ai/positioning.lua` does not exist.

- [ ] **Step 3: Implement the module**

Create `Auto Loot Bots/lua/combat_ai/positioning.lua`:

```lua
-- Auto Loot Bots :: combat positioning -- firing positions for a fighting crew (v5.8)
--
-- The Crew Combat Brain's answer to "where should this bot stand". Distinct
-- from survival's hold_cover on exactly the line the boundary tests draw:
-- hold_cover compares a danger scalar and knows nothing about enemies; this
-- module asks for a sightline to the crew focus target, which makes it combat
-- and puts it here, under the brain, behind the advanced_positioning
-- capability an external provider can take away.
--
-- It rides the existing behaviour manager -- same gentle objectives, same
-- availability gate, same suspension respect -- so it can never fight vanilla
-- for a bot; it only redirects genuinely idle ones. Utility is capped BELOW
-- hold_cover: a bot standing in fire gets out of it first and finds angles
-- second.

local ALB = _G.AutoLootBots

ALB.combat_positioning = ALB.combat_positioning or {}
local PO = ALB.combat_positioning

-- Eye height added to both ends of a sightline probe: two points on the floor
-- see each other through every waist-high railing a standing shooter shoots over.
local EYE_HEIGHT = 150

--============================================================================
-- pure election
--============================================================================

-- `n` points on a circle around `center`. Component-wise construction -- the
-- headless mock's Vector3 carries no operator overloads.
function PO.ring(center, radius, n)
	local out = {}
	n = n or 8
	for i = 0, n - 1 do
		local a = (i / n) * 2 * math.pi
		out[#out + 1] = _G.Vector3(
			center.x + math.cos(a) * radius,
			center.y + math.sin(a) * radius,
			center.z)
	end
	return out
end

-- One point's worth as a firing position. Ground advantage and a sightline
-- reward, danger a penalty; the weights make a clear sightline worth crossing
-- half the advantage scale for, which is the tuning playtests will move.
function PO.spot_score(pos, evaluate)
	local danger = evaluate.danger(pos) or 0
	local advantage = evaluate.advantage(pos) or 0
	local sees = evaluate.sees_focus(pos) and 25 or 0
	return advantage * 10 - danger * 5 + sees
end

-- The best acceptable candidate, or nil. A point at or above `danger_limit` is
-- not ranked low -- it is out of the contest, because "the open ground has the
-- best angles" is true in every firefight and must never win.
function PO.best_position(candidates, evaluate, opts)
	local limit = (opts and opts.danger_limit) or 2.0
	local best, best_score
	for i = 1, #candidates do
		local p = candidates[i]
		if (evaluate.danger(p) or 0) < limit then
			local score = PO.spot_score(p, evaluate)
			if not best_score or score > best_score then
				best, best_score = p, score
			end
		end
	end
	return best, best_score
end

--============================================================================
-- the behaviour descriptor (engine-facing)
--============================================================================

local function scratch(ctx, name)
	ctx[name] = ctx[name] or {}
	return ctx[name]
end

-- Live crew positions other than `bot` -- same gathering the survival
-- behaviours use, local here because theirs is private to their module.
local function crew_positions(ctx, bot)
	local out = {}
	for _, list in ipairs({ ctx.allies or {}, ctx.players or {} }) do
		for _, u in ipairs(list) do
			if ALB.util.is_alive(u) and u ~= bot then out[#out + 1] = u:position() end
		end
	end
	return out
end

local function eye(p)
	return _G.Vector3(p.x, p.y, p.z + EYE_HEIGHT)
end

local COMBAT_MOVE = { haste = "run" }

if ALB.behavior and ALB.behavior.register_behavior then
	ALB.behavior:register_behavior({
		id = "combat_position",
		setting = "behavior_combat_position",
		capability = "advanced_positioning",
		can_run = function(_bot, ctx)
			return ctx.loud
				and ALB.danger ~= nil and ALB.danger.elevated()
				and ALB.combat_brain ~= nil and ALB.combat_brain:master_enabled()
		end,
		utility = function(bot, ctx)
			local focus = ALB.combat_brain and ALB.combat_brain:focus()
			local slot = scratch(ctx, "_firing")
			local key = bot:key()
			slot[key] = nil
			if not (focus and focus.pos and ALB.danger) then return 0 end
			local bpos = bot:position()
			local evaluate = {
				danger = function(p) return ALB.danger.at(p) end,
				advantage = function(p) return ALB.danger.advantage_at(p) end,
				-- Unknown sightlines count as blind: a bot must not be marched
				-- somewhere on the promise of an angle nobody has verified.
				sees_focus = function(p)
					return ALB.danger.clear(eye(p), eye(focus.pos), false)
				end,
			}
			local candidates = PO.ring(bpos,
				ALB.C.combat_position_ring or 800, 8)
			for _, p in ipairs(crew_positions(ctx, bot)) do
				candidates[#candidates + 1] = p
			end
			local best, score = PO.best_position(candidates, evaluate, {
				danger_limit = ALB.C.combat_position_danger_limit or 2.0,
			})
			if not best then return 0 end
			-- Moving costs a walk under fire, so the new spot has to beat where
			-- the bot already stands by a real margin, not on paper.
			local here = PO.spot_score(bpos, evaluate)
			if score <= here + 10 then return 0 end
			slot[key] = best
			return math.min(ALB.C.combat_position_utility or 35,
				15 + (score - here))
		end,
		act = function(bot, ctx)
			local pos = scratch(ctx, "_firing")[bot:key()]
			if not pos then return false end
			return ALB.behavior:_reposition(bot, pos, COMBAT_MOVE)
		end,
	})
end

return PO
```

- [ ] **Step 4: Run the full suite**

Run: `python tests/run.py`
Expected: ALL pass. Watch `test_contract_boundary.lua` specifically: the descriptor declares `capability = "advanced_positioning"` outside `lua/providers/`, which is legal exactly because Task 1 made it servable — if that test fails, Task 1 was not completed correctly; fix the contract, never this module.

- [ ] **Step 5: Commit**

```bash
git add "Auto Loot Bots/lua/combat_ai/positioning.lua" "Auto Loot Bots/tests/test_combat_positioning.lua" "Auto Loot Bots/tests/run_tests.lua"
git commit -m "feat: firing-position behaviour driven by the crew focus"
```

---

### Task 6: Settings surface — menu, options page, localization

**Files:**
- Modify: `Auto Loot Bots/lua/menu.lua` (four callbacks)
- Modify: `Auto Loot Bots/menu/options.json` (four items)
- Modify: `Auto Loot Bots/loc/english.txt` (eight strings)

**Interfaces:**
- Consumes: the four settings added in Task 3 (`combat_brain_enabled`, `targeting_focus_fire`, `behavior_combat_position`, `combat_brain_range`).
- Produces: in-game menu entries; `tests/test_menu_coverage.lua` and `tests/test_config.lua` green.

- [ ] **Step 1: Add the menu callbacks**

In `Auto Loot Bots/lua/menu.lua`, after the `alb_set_legacy_combat_assist` line (menu.lua:91), add:

```lua
	-- v5.8: the Crew Combat Brain
	MenuCallbackHandler.alb_set_combat_brain_enabled = on_toggle("combat_brain_enabled")
	MenuCallbackHandler.alb_set_targeting_focus_fire = on_toggle("targeting_focus_fire")
	MenuCallbackHandler.alb_set_behavior_combat_position = on_toggle("behavior_combat_position")
	MenuCallbackHandler.alb_set_combat_brain_range = on_number("combat_brain_range")
```

- [ ] **Step 2: Add the options items**

In `Auto Loot Bots/menu/options.json`, locate the item whose callback is `alb_set_external_combat_ai` (a toggle) and the item whose callback is `alb_set_combat_suspend_danger` (a slider). Duplicate the toggle item three times and the slider item once, placing the four copies directly before the `alb_set_external_combat_ai` item, and set on the copies (keeping every other field exactly as the original has it):

| Copy of | `id` | `callback` | `title` / `description` keys | `value`/`default` | slider bounds |
|---|---|---|---|---|---|
| toggle | `alb_combat_brain_enabled` | `alb_set_combat_brain_enabled` | `alb_combat_brain_enabled_title` / `_desc` | `true` | — |
| toggle | `alb_targeting_focus_fire` | `alb_set_targeting_focus_fire` | `alb_targeting_focus_fire_title` / `_desc` | `true` | — |
| toggle | `alb_behavior_combat_position` | `alb_set_behavior_combat_position` | `alb_behavior_combat_position_title` / `_desc` | `true` | — |
| slider | `alb_combat_brain_range` | `alb_set_combat_brain_range` | `alb_combat_brain_range_title` / `_desc` | `3000` | `min` 1000, `max` 6000, `step` 250 |

(The JSON schema is whatever the duplicated items already use — mirror it field-for-field; `tests/test_menu_coverage.lua` cross-checks ids, callbacks and settings and will name any mismatch.)

- [ ] **Step 3: Add the localization strings**

In `Auto Loot Bots/loc/english.txt`, after the `alb_external_combat_ai_desc` line (loc/english.txt:73), add:

```
	"alb_combat_brain_enabled_title":	"Crew Combat Brain",
	"alb_combat_brain_enabled_desc":	"The built-in combat tactics layer: your bots concentrate fire on one priority target and take firing positions during a fight. An external combat-AI mod still takes over whatever it registers for. On by default.",
	"alb_targeting_focus_fire_title":	"Focus fire",
	"alb_targeting_focus_fire_desc":	"The crew elects one priority target - cloakers, tasers, dozers and medics first - and every bot that can see it shoots it. Off means each bot picks targets on its own, as vanilla does. On by default.",
	"alb_behavior_combat_position_title":	"Take firing positions",
	"alb_behavior_combat_position_desc":	"During a fight, idle bots move to spots with a clear line to the crew's target, friendly ground and low danger - instead of standing wherever the fight found them. On by default.",
	"alb_combat_brain_range_title":	"Engagement range",
	"alb_combat_brain_range_desc":	"How far away an enemy can be and still be elected as the crew's focus target. Lower keeps the crew working close; higher lets them commit to distant threats. Default 3000.",
```

- [ ] **Step 4: Run the full suite**

Run: `python tests/run.py`
Expected: ALL pass — `test_menu_coverage.lua` is the check this task exists to satisfy. If it fails it names the exact missing/mismatched id; fix the named file.

- [ ] **Step 5: Commit**

```bash
git add "Auto Loot Bots/lua/menu.lua" "Auto Loot Bots/menu/options.json" "Auto Loot Bots/loc/english.txt"
git commit -m "feat: menu and localization for the crew combat brain"
```

---

### Task 7: Wiring — load order, hook install, version, docs

**Files:**
- Modify: `Auto Loot Bots/lua/init.lua` (load the three modules)
- Modify: `Auto Loot Bots/lua/core/hooks.lua` (install the attention hook)
- Modify: `Auto Loot Bots/mod.txt` (version)
- Modify: `Auto Loot Bots/CHANGELOG.md` (new section)
- Modify: `Auto Loot Bots/docs/COMBAT-API.md` (capability table)

**Interfaces:**
- Consumes: everything above.
- Produces: the brain live in-game at boot; documentation matching the shipped contract.

- [ ] **Step 1: Wire the load order**

In `Auto Loot Bots/lua/init.lua`, directly after the `load_module("survival/behaviors.lua")` line (init.lua:148), add:

```lua
-- v5.8 the Crew Combat Brain: first-party combat tactics as the built-in
-- default provider. Loaded after the behaviour manager and survival (its
-- descriptor joins their contest) and after the provider registry (its gates
-- ask serves()). An external provider that registers takes what it claims.
load_module("combat_ai/targeting.lua")        -- v5.8 threat scoring + focus fire
load_module("combat_ai/brain.lua")            -- v5.8 focus election + gates
load_module("combat_ai/positioning.lua")      -- v5.8 firing-position behaviour
```

- [ ] **Step 2: Install the hook at boot**

In `Auto Loot Bots/lua/core/hooks.lua`, inside `H:install()` (hooks.lua:42), directly before the function's final log line (grep `vanilla event hooks installed`), add:

```lua
	-- v5.8: focus-fire attention override. Failure is survivable and logged --
	-- the brain's positioning still works, bots just aim vanilla.
	if ALB.targeting and ALB.targeting.install then
		local ok = ALB.util.try(function() return ALB.targeting.install() end,
			"targeting hook install")
		if not ok then
			ALB.logger:info(ALB.logger.SUB.combat, nil,
				"focus-fire hook unavailable; vanilla target selection stays")
		end
	end
```

- [ ] **Step 3: Version and changelog**

- `Auto Loot Bots/mod.txt`: change `"version" : "5.7.0-dev"` to `"version" : "5.8.0-dev"`.
- `Auto Loot Bots/CHANGELOG.md`: insert above the `## 5.7.0-dev` section:

```markdown
## 5.8.0-dev — The Crew Combat Brain (in progress)

Auto Loot Bots grows its own combat tactics — as the built-in default provider,
so every promise the v5.7 provider API makes to external combat-AI mods still
holds: register, claim a capability, and the brain steps aside for exactly that
capability, in the same scan.

### Added
- **The Crew Combat Brain** (`lua/combat_ai/`). Phase 1 of three (tactics, then
  stats, then maneuvers/special actions — see
  `docs/superpowers/specs/2026-08-13-combat-system-design.md`).
- **Focus fire** (`lua/combat_ai/targeting.lua`, `lua/combat_ai/brain.lua`).
  Each scan the brain elects one crew focus target — specials first (cloaker,
  taser, dozer, medic, sniper), closer first, with hysteresis so the crew's aim
  does not flip between comparable threats. A guarded wrap of
  `TeamAILogicIdle._get_priority_attention` (the one choke point every team-AI
  logic state consults) swaps the elected target in when the bot can genuinely
  fight it: identified, combat reaction, inside the engagement range. Any error
  restores vanilla aim.
- **Firing positions** (`lua/combat_ai/positioning.lua`). A `combat_position`
  behaviour on the existing utility manager: idle bots in a hot fight move to
  points with a verified sightline to the focus target, friendly ground and low
  danger. Capped below `hold_cover` — a bot standing in fire gets out first and
  finds angles second. Serves `advanced_positioning` and withdraws the moment an
  external provider claims it.
- Menu: Crew Combat Brain master toggle, focus fire, firing positions,
  engagement range — all on by default, tuned for Death Sentence.

### Changed
- **`engage`, `target_selection` and `advanced_positioning` are now servable by
  the built-in provider** (`providers/contract.lua`). Ownership still defaults
  per capability and an external claimant still wins outright; what changes is
  that an unclaimed core capability now falls to the Crew Brain instead of
  being unserved. `suppression`, `flanking` and `combat_planning` remain
  unserved until Phase 3 implements them.
- The combat bridge is intentionally unchanged: it stands down when the
  built-in owns `engage`, so the brain never pauses logistics — bots fight when
  vanilla decides they fight, only better aimed and better placed.
```

- [ ] **Step 4: Update the API doc**

In `Auto Loot Bots/docs/COMBAT-API.md`, in the capabilities table (lines 53-64), change the "Claiming it replaces" cells:

- `engage` → `the Crew Brain's engagement (v5.8)`
- `target_selection` → `the Crew Brain's focus fire (v5.8)`
- `advanced_positioning` → `the Crew Brain's firing positions (v5.8)`

and add one sentence directly under the table:

```markdown
Since v5.8 Auto Loot Bots ships its own tactics layer (the Crew Combat Brain)
behind the same ownership rules: it is the built-in default, it never competes
on priority, and a capability you claim is yours outright — the brain steps
aside for exactly that capability in the same scan, and takes it back when you
unregister or fail.
```

- [ ] **Step 5: Run the full suite, verify, commit**

Run: `python tests/run.py`
Expected: ALL pass (`test_version.lua` checks mod.txt/changelog agreement; if it fails it names the mismatch).

```bash
git add "Auto Loot Bots/lua/init.lua" "Auto Loot Bots/lua/core/hooks.lua" "Auto Loot Bots/mod.txt" "Auto Loot Bots/CHANGELOG.md" "Auto Loot Bots/docs/COMBAT-API.md"
git commit -m "feat: wire the crew combat brain into boot, menu docs and v5.8.0-dev"
```

---

## After the plan: in-game validation (playtest-driven, per the standing agreement)

Not a task for the executor — this is the user's loop: run a loud Death Sentence heist, watch for `crew focus:` lines in the `[ALB]` log, confirm bots visibly concentrate fire on specials and relocate during fights, and report anything strange with the log. Fixes come from those logs only.

## Self-review notes

- **Spec coverage:** Phase 1 items all mapped — brain/targeting/positioning modules (Tasks 2-5), built-in default registration via contract (Task 1), menu settings (Task 6), wiring + docs (Task 7). Stats and special actions are Phases 2-3, deliberately absent.
- **Type consistency:** `TG.elect(rows, opts)` consumed by `CB:tick` with `{ key, type, dist }` rows — matches. `CB:focus()` shape `{ key, type, score, t, pos }` consumed by positioning's `focus.pos` — matches. `CB:master_enabled()` used by the descriptor's `can_run` — defined in Task 3.
- **Known engine-risk points** (accepted; playtest will judge): `attention_data.reaction` freshness inside the hook, and mock `Vector3` field access (`.x/.y/.z`) — both degrade to vanilla behavior on failure by construction.
