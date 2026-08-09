-- Enhanced Team AI (loud) :: engine patching
--
-- The ONLY module in this mod that writes to an engine table. Everything else
-- registers its intent here and is otherwise pure. That is what makes "installs
-- nothing during stealth" a property you can test rather than a claim.
--
-- Three rules, each with a test behind it:
--
--   Install late.   Not at load -- on the first alarm. A stealth-only heist then
--                   leaves the engine byte-for-byte untouched, and installing
--                   last makes us the outermost wrapper, which is the friendliest
--                   position for every other mod.
--
--   Always chain.   We capture whatever function is in the slot at install time
--                   and call it. A mod that patched before us keeps working. We
--                   never assume the function we found is vanilla's.
--
--   Never escape.   Every wrapper runs inside pcall. A bug in this mod must
--                   degrade to "the bot behaves like vanilla", never to a crash
--                   inside an engine callback.

local ETAL = _G.EnhancedTeamAILoud
local U = ETAL.util
local L = ETAL.log
local E = ETAL.events

local PATCH = {
	_registered = {},
	_installed = false,
	_failed = 0,
	_slots = {},
}

-- Declare intent. `factory(original)` must return the replacement function.
function PATCH:register(table_name, field, factory)
	if type(table_name) ~= "string" or type(field) ~= "string" or type(factory) ~= "function" then
		return false
	end
	self._registered[#self._registered + 1] = {
		table_name = table_name,
		field = field,
		factory = factory,
	}
	return true
end

function PATCH:count() return #self._registered end
function PATCH:installed() return self._installed end
function PATCH:failed_count() return self._failed end

-- Wrap `replacement` so nothing it does can reach the engine as an error. On a
-- failure the original's result is returned instead, which is exactly "behave
-- like vanilla".
--
-- The fast path takes fixed arguments and returns fixed values, so it allocates
-- nothing. That matters: this sits on top of
-- TeamAILogicIdle._get_priority_attention, which runs several times a second for
-- every bot from four logic states, and on
-- CopLogicAttack._chk_wants_to_take_cover, which TeamAILogicAssault.update calls
-- every frame per bot. Packing a varargs table per invocation there is GC churn
-- on the game's hottest AI path.
--
-- Four in and three out covers every seam this mod registers, verified against
-- the source:
--   _get_priority_attention(data, objects, reaction_func, cool) -> att, slot, reaction
--   _upd_enemy_detection(data, is_synchronous)                  -> (nothing)
--   _chk_wants_to_take_cover(data, my_data)                     -> bool
-- A wider call would mean the engine changed under us, so it falls back to a
-- correct-but-allocating path rather than silently dropping an argument.
PATCH.FAST_ARITY = 4

-- Pack a call's results while recording how many there were, so a nil in the
-- middle cannot shorten the list the way `#` would.
local function pack(...)
	return { n = select("#", ...), ... }
end

local function contain(context, replacement, original)
	return function(...)
		local argc = select("#", ...)
		if argc > PATCH.FAST_ARITY then
			local args = { ... }
			local ok, packed = pcall(function()
				return pack(replacement(unpack(args, 1, argc)))
			end)
			if ok then return unpack(packed, 1, packed.n) end
			U.report(context, packed)
			return original(unpack(args, 1, argc))
		end

		local a, b, c, d = ...
		local ok, r1, r2, r3 = pcall(replacement, a, b, c, d)
		if ok then return r1, r2, r3 end

		U.report(context, r1)
		return original(a, b, c, d)
	end
end

function PATCH:install()
	if self._installed then return true end

	local installed_any = false
	for _, entry in ipairs(self._registered) do
		local target = _G[entry.table_name]
		local slot_name = entry.table_name .. "." .. entry.field

		if type(target) ~= "table" then
			self._failed = self._failed + 1
			if L then L:warn(L.SUB.patch, "no such class: %s", entry.table_name) end
		elseif type(target[entry.field]) ~= "function" then
			self._failed = self._failed + 1
			if L then L:warn(L.SUB.patch, "no such function: %s", slot_name) end
		else
			local original = target[entry.field]
			local ok, replacement = U.try("patch.factory." .. slot_name, entry.factory, original)

			if not ok or type(replacement) ~= "function" then
				self._failed = self._failed + 1
				if L then L:warn(L.SUB.patch, "wrapper factory failed for %s", slot_name) end
			else
				local wrapped = contain("patch.call." .. slot_name, replacement, original)
				target[entry.field] = wrapped
				self._slots[#self._slots + 1] = {
					table_name = entry.table_name,
					field = entry.field,
					original = original,
					installed = wrapped,
				}
				installed_any = true
				if L then L:debug(L.SUB.patch, "installed %s", slot_name) end
			end
		end
	end

	self._installed = installed_any
	if installed_any then
		if L then
			L:info(L.SUB.patch, "installed %d of %d seam(s)", #self._slots, #self._registered)
		end
		if E then E:publish("patches_installed", #self._slots) end
	end
	return self._installed
end

-- Put the originals back, but only where we are still the outermost wrapper.
-- Unhooking from the middle of a chain would leave a mod above us calling a
-- function that no longer routes to it.
function PATCH:restore()
	local restored, skipped = 0, 0
	for i = #self._slots, 1, -1 do
		local slot = self._slots[i]
		local target = _G[slot.table_name]
		if target and target[slot.field] == slot.installed then
			target[slot.field] = slot.original
			restored = restored + 1
			table.remove(self._slots, i)
		else
			skipped = skipped + 1
		end
	end

	if skipped > 0 and L then
		L:info(L.SUB.patch, "left %d seam(s) in place: another mod is layered above us", skipped)
	end

	self._installed = #self._slots > 0
	return restored
end

-- Install on the first alarm and never again. This is the only trigger.
function PATCH:listen()
	if not E then return false end
	E:subscribe("loud_opened", "patch.apply", function()
		PATCH:install()
	end)
	return true
end

function PATCH:reset()
	self:restore()
	self._registered = {}
	self._slots = {}
	self._installed = false
	self._failed = 0
end

if ETAL then ETAL.patch = PATCH end

return PATCH
