-- Stacker And Collector :: the three game hooks
--
-- Everything here chains: PostHook and PreHook append to SuperBLT's per-function
-- hook list, so other mods hooking the same functions keep working, in any load
-- order. Each attachment is feature-detected and pcall-guarded -- a class or
-- method missing from some future build is skipped, never fatal -- and each is
-- installed at most once, because install() is deliberately called from more
-- than one entry point.

local SNC = _G.StackerAndCollector
local Log = SNC.log

SNC.hooks = SNC.hooks or {}
local Hooks_ = SNC.hooks

Hooks_._done = Hooks_._done or {}

local function attach(kind, class_name, method, id, fn)
	local api = rawget(_G, "Hooks")

	if type(api) ~= "table" or type(api[kind]) ~= "function" then
		return false
	end

	local class = rawget(_G, class_name)

	if type(class) ~= "table" or type(class[method]) ~= "function" then
		Log:debug("skip %s:%s (not present in this build)", class_name, method)

		return false
	end

	local ok, err = pcall(api[kind], api, class, method, id, fn)

	if not ok then
		Log:warn("could not hook %s:%s -- %s", class_name, method, tostring(err))

		return false
	end

	Log:debug("hooked %s:%s", class_name, method)

	return true
end

local function once(key, fn)
	if Hooks_._done[key] then
		return false
	end

	if not fn() then
		return false
	end

	Hooks_._done[key] = true

	return true
end

-- Idempotent and re-entrant: attached to two different game load points, it
-- installs whatever has become available by the time each one runs.
function Hooks_:install()
	local installed = 0

	-- Bulk patch, once tweak data exists. It has to be TweakData:init rather
	-- than EquipmentsTweakData:init, because the catalog reads
	-- tweak_data.interaction -- built at tweakdata.lua:772, after
	-- self.equipments at :727 -- and both are only complete here.
	if once("tweak_data", function()
		return attach("PostHook", "TweakData", "init", "StackerAndCollector_TweakDataInit", function(tweak)
			SNC.patch:apply_all(tweak)
		end)
	end) then
		installed = installed + 1
	end

	-- The two lazy-path chokepoints. Every route by which an item is granted
	-- (interaction, world pickup, mission element, network transfer) passes
	-- through add_special, and every pickup gate passes through
	-- can_pickup_equipment, so between them nothing is missed.
	if once("add_special", function()
		return attach("PreHook", "PlayerManager", "add_special", "StackerAndCollector_AddSpecial", function(_, params)
			if type(params) == "table" then
				SNC.patch:ensure(params.equipment or params.name)
			end
		end)
	end) then
		installed = installed + 1
	end

	if once("can_pickup_equipment", function()
		return attach("PreHook", "PlayerManager", "can_pickup_equipment", "StackerAndCollector_CanPickup", function(_, name)
			SNC.patch:ensure(name)
		end)
	end) then
		installed = installed + 1
	end

	-- Late-load safety. If tweak data was already built before we got here --
	-- unusual load order, a reload, another mod constructing it early -- the
	-- post-hook above will never fire for that instance, so patch what exists
	-- right now. apply_all is idempotent, so doing this on every call is free.
	SNC.patch:apply_all()

	return installed
end
