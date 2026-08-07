-- Auto Loot Bots :: world sensing (read-only)
--
-- Observes the world without mutating it. Sub-modules:
--   util   small helpers (alive checks, safe pcall, distance)
--   bags   find loose, deliverable loot bags
--   bots   find AI teammates and classify their availability
--
-- Navigation lookups live in nav.lua; destination discovery lives in
-- destinations.lua. All game-facing calls are defensive so one odd unit can
-- never crash the controller tick.

local ALB = _G.AutoLootBots

--============================================================================
-- util
--============================================================================
ALB.util = ALB.util or {}
local util = ALB.util

function util.is_alive(unit)
	return unit and alive(unit) and true or false
end

-- pcall wrapper that logs instead of letting one bad unit break the whole tick.
-- Returns the function's first result on success, nil on failure.
--
-- This is the mod's de facto exception channel, so v4.1 raises it from DEBUG to
-- WARN: a guarded call that fails is a real defect, and whispering it at DEBUG
-- meant nobody ever saw one. The message is formatted only past the level gate --
-- the old form concatenated its string before the gate could discard it, which on
-- a hot path is exactly the cost this layer is supposed to avoid.
function util.try(fn, context)
	local ok, res = pcall(fn)
	if not ok then
		local L = ALB.logger
		L:warn(L.SUB.misc, nil, "guarded '%s' failed: %s", tostring(context), tostring(res))
		return nil
	end
	return res
end

function util.dis(a, b)
	return mvector3.distance(a, b)
end

--============================================================================
-- bags
--============================================================================
ALB.bags = ALB.bags or {}
local bags = ALB.bags

-- v4.1: "why is it ignoring that bag?" is a question the loot filter can answer,
-- but there are far too many rejections per scan to log one line each -- a busy
-- heist would produce hundreds a second. So rejections are COUNTED by reason and
-- reported as a single summary line.
--
-- The counters are gated on the diagnostics layer being on, which keeps the filter
-- itself free in production: note_rejected returns before touching the table.
bags._rejected = bags._rejected or {}

function bags.note_rejected(reason)
	local L = ALB.logger
	if not (L and L.enabled) then return end
	bags._rejected[reason] = (bags._rejected[reason] or 0) + 1
end

function bags.rejection_counts() return bags._rejected end

function bags.reset_rejections() bags._rejected = {} end

-- "special=12 too_cheap=3", reasons sorted so consecutive summaries line up and
-- a changing count is easy to spot by eye.
function bags.rejection_summary()
	local parts = {}
	for reason, n in pairs(bags._rejected) do
		parts[#parts + 1] = reason .. "=" .. n
	end
	table.sort(parts)
	return table.concat(parts, " ")
end

-- Bags whose carry type carries the AI_carry flag are ones the base game already
-- lets enemy AI steal. Used only when the user opts into "respect AI_carry".
function bags.is_ai_carriable(carry_id)
	local tweak = tweak_data.carry and tweak_data.carry[carry_id]
	return tweak and tweak.AI_carry and true or false
end

-- Body bags / hostages use the "being" carry type; excluded by default so bots
-- don't run corpses to the van instead of loot. (These also carry the
-- no_area_trigger_detection flag, so they can't be secured the normal way.)
function bags.is_special(carry_id)
	local tweak = tweak_data.carry and tweak_data.carry[carry_id]
	return tweak and tweak.type == ALB.C.special_carry_type and true or false
end

-- Returns the CarryData extension if the unit is a loose, deliverable bag,
-- otherwise nil. "Loose" = on the ground, unsecured, not carried, not on a zipline.
function bags.deliverable_carry_data(unit)
	-- v4.1: every `return nil` below names why the bag was skipped. The reason is
	-- counted, never logged per bag -- a busy heist rejects hundreds per second, and
	-- the aggregate is what actually answers "why is it ignoring that bag?".
	local reject = bags.note_rejected
	if not util.is_alive(unit) then return nil end
	local cd = unit.carry_data and unit:carry_data()
	if not cd then return nil end
	if not cd.value or cd:value() <= 0 then reject("no_value") return nil end
	if cd.can_secure and not cd:can_secure() then reject("cannot_secure") return nil end
	if cd.is_linked_to_unit and cd:is_linked_to_unit() then reject("already_carried") return nil end
	if cd.is_attached_to_zipline_unit and cd:is_attached_to_zipline_unit() then
		reject("on_zipline")
		return nil
	end
	local carry_id = cd:carry_id()
	if not carry_id then reject("no_carry_id") return nil end
	local s = ALB.settings
	if s.respect_ai_carry and not bags.is_ai_carriable(carry_id) then
		reject("not_ai_carriable")
		return nil
	end
	if s.exclude_special_bags and bags.is_special(carry_id) then reject("special") return nil end
	if cd:value() < (s.min_bag_value or 0) then reject("too_cheap") return nil end
	return cd
end

-- Enumerate every loose deliverable bag. Slot 14 is the exact slot the game's
-- own loot area triggers scan, so we see precisely what the game counts as loot.
function bags.find_loose()
	local out = {}
	local units = World:find_units_quick("all", 14)
	if not units then return out end
	for _, unit in ipairs(units) do
		local cd = util.try(function() return bags.deliverable_carry_data(unit) end, "bag scan")
		if cd then
			out[#out + 1] = {
				unit = unit,
				key = unit:key(),
				cd = cd,
				pos = unit:position(),
				value = cd:value(),
				carry_id = cd:carry_id(),
			}
		end
	end
	return out
end

--============================================================================
-- bots
--============================================================================
ALB.bots = ALB.bots or {}
local bots = ALB.bots

-- Down / dying / cuffed: never given loot work; bag recovered if carrying.
function bots.is_incapacitated(unit)
	local dmg = unit.character_damage and unit:character_damage()
	if dmg then
		if dmg.dead and dmg:dead() then return true end
		if dmg.need_revive and dmg:need_revive() then return true end
		if dmg.arrested and dmg:arrested() then return true end
	end
	local mov = unit.movement and unit:movement()
	if mov and mov.downed and mov:downed() then return true end
	return false
end

function bots.is_carrying(unit)
	local mov = unit.movement and unit:movement()
	return mov and mov.carrying_bag and mov:carrying_bag() and true or false
end

function bots.carried_bag(unit)
	local mov = unit.movement and unit:movement()
	-- CopMovement:carrying_bag() is only a boolean status query. The actual
	-- linked bag is retained separately by the vanilla movement extension.
	local bag = mov and mov._carry_unit
	if util.is_alive(bag) then return bag end
	return nil
end

function bots.current_objective(unit)
	local brain = unit.brain and unit:brain()
	return brain and brain.objective and brain:objective() or nil
end

-- True while the player has issued an explicit order the mod must never stomp.
function bots.is_player_commanded(unit)
	local mov = unit.movement and unit:movement()
	if mov and mov.should_stay and mov:should_stay() then return true end
	local obj = bots.current_objective(unit)
	if obj and (obj.called or obj.type == "revive") then return true end
	return false
end

-- Iterate the group-AI registry of AI teammates (bots only -- never players).
function bots.all_bots()
	local out = {}
	local gstate = managers.groupai and managers.groupai:state()
	if not gstate or not gstate.all_AI_criminals then return out end
	for _, entry in pairs(gstate:all_AI_criminals()) do
		local unit = entry and entry.unit
		if util.is_alive(unit) and unit.brain and unit:brain() then
			out[#out + 1] = unit
		end
	end
	return out
end

local function passes_availability_gate(unit)
	local brain = unit:brain()
	if brain.is_available_for_assignment then
		local ok, avail = pcall(function() return brain:is_available_for_assignment() end)
		if ok and not avail then return false end
	end
	return true
end

-- v5.7: is somebody else driving this bot right now?
--
-- An external combat AI suspends a bot's logistics while it fights with it. The
-- bot's existing work is untouched -- bag still linked, reservation still held --
-- but no NEW work may be stacked on top of a bot another system is steering.
--
-- A lookup only, and guarded: bot keys are engine userdata, and a sensor that
-- raises here would take the whole availability scan down with it.
local function suspended(unit)
	local SUS = ALB.suspension
	if not (SUS and SUS.is_suspended) then return false end
	local ok, yes = pcall(function() return SUS:is_suspended(unit:key()) end)
	return (ok and yes) and true or false
end

-- Candidate for a NEW pickup job right now?
function bots.can_take_new_job(unit)
	if not util.is_alive(unit) then return false end
	local brain = unit.brain and unit:brain()
	if not brain then return false end
	if bots.is_incapacitated(unit) then return false end
	if bots.is_player_commanded(unit) then return false end
	if suspended(unit) then return false end
	if bots.is_carrying(unit) then return false end            -- carriers resume, not re-assign
	local obj = bots.current_objective(unit)
	if obj and obj.alb_job then return false end               -- already on one of our jobs
	if obj and obj.alb_task then return false end              -- committed to a v4 coordinator task
	-- v5: a blackboard claim IS a commitment, even before an objective exists. The
	-- interaction driver claims a target on assignment and only issues the move
	-- objective on the NEXT tick, so without this the loot scheduler sees a bot
	-- with no alb_task objective in that window and hands it a bag -- leaving the
	-- bot reserved for a drill and carrying loot at once, with one of the two jobs
	-- silently abandoned. A lookup only: claim keys are engine userdata and must
	-- never be sorted.
	local bb = ALB.blackboard
	if bb and bb.count_by then
		local okc, n = pcall(function() return bb:count_by(unit:key()) end)
		if okc and (n or 0) > 0 then return false end
	end
	return passes_availability_gate(unit)
end

-- Like can_take_new_job but for a bot already carrying a bag (drops the
-- "not carrying" exclusion). Used by the resume path.
function bots.can_resume(unit)
	if not util.is_alive(unit) then return false end
	local brain = unit.brain and unit:brain()
	if not brain then return false end
	if bots.is_incapacitated(unit) then return false end
	if bots.is_player_commanded(unit) then return false end
	-- A suspended carrier keeps its bag and its job; it simply is not re-driven
	-- until whoever suspended it lets go.
	if suspended(unit) then return false end
	return passes_availability_gate(unit)
end

function bots.available()
	local out = {}
	for _, unit in ipairs(bots.all_bots()) do
		if bots.can_take_new_job(unit) then
			out[#out + 1] = unit
		end
	end
	return out
end

function bots.carrying_bots()
	local out = {}
	for _, unit in ipairs(bots.all_bots()) do
		if bots.is_carrying(unit) then
			out[#out + 1] = unit
		end
	end
	return out
end
